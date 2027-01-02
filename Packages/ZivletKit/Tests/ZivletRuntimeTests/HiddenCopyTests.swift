import Darwin
import Foundation
import TestSupport
import Testing
import ZivletCore

@testable import ZivletRuntime

@Suite("Hidden copies: what is removed, and what never is")
struct HiddenCopyTests {
    private let dir: TempDir
    private let records: HiddenCopyRecords

    init() throws {
        dir = try TempDir(prefix: "zivlet-hidden")
        records = HiddenCopyRecords(directory: dir.url.appending(path: "Copies"))
    }

    private func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    private func info(_ url: URL) -> stat {
        var info = stat()
        #expect(lstat(url.path, &info) == 0)
        return info
    }

    @Test func onlyRecordedCopiesAreRemoved() throws {
        let mine = HiddenCopy.newPlace(in: dir.url)
        let other = HiddenCopy.newPlace(in: dir.url)
        for copy in [mine, other] { try dir.file(copy.lastPathComponent + "/f") }
        #expect(records.add(mine) == nil)
        for record in records.all() { records.removeLeftover(record) }
        #expect(!exists(mine) && exists(other) && records.all().isEmpty)
    }

    /// A record that names anything else, by damage or by someone's hand, does nothing.
    @Test func aRecordOfAnotherNameIsIgnored() throws {
        let file = try dir.file("mine.txt")
        #expect(records.add(file) == EINVAL)
        let record = HiddenCopyRecords.Record(copy: file, ownerPID: 1, volume: nil)
        try dir.folder("Copies")
        try JSONEncoder().encode(record).write(
            to: dir.url.appending(path: "Copies/\(UUID().uuidString).json"))
        #expect(records.all().isEmpty && exists(file))
    }

    @Test func aRecordWaitsForItsDrive() throws {
        let copy = HiddenCopy.newPlace(in: dir.url)
        try dir.file(copy.lastPathComponent)
        #expect(records.add(copy) == nil)
        let away = HiddenCopyRecords.Record(copy: copy, ownerPID: 1, volume: UUID())
        records.removeLeftover(away)
        #expect(exists(copy) && records.all().count == 1)
        records.removeLeftover(away, now: Date(timeIntervalSinceNow: OrphanReaper.longestKept + 60))
        #expect(exists(copy) && records.all().isEmpty)
    }

    @Test func aRunningZivletsCopyStays() async throws {
        let copy = HiddenCopy.newPlace(in: dir.url)
        try dir.file(copy.lastPathComponent)
        let record = HiddenCopyRecords.Record(copy: copy, ownerPID: 1, volume: nil)
        try dir.folder("Copies")
        let name = copy.lastPathComponent.dropFirst(HiddenCopy.prefix.count) + ".json"
        try JSONEncoder().encode(record).write(to: dir.url.appending(path: "Copies/\(name)"))
        records.removeLeftovers(isAlive: { _ in true })
        try await Task.sleep(for: .milliseconds(200))
        #expect(exists(copy) && records.all() == [record])
    }

    @Test func removingLeavesAnotherHardLinkAsItWas() throws {
        let kept = try dir.file("kept", "text")
        let copy = try dir.folder("copy")
        #expect(link(kept.path, copy.path + "/linked") == 0)
        #expect(chmod(kept.path, 0o400) == 0 && chflags(kept.path, UInt32(UF_IMMUTABLE)) == 0)
        defer { chflags(kept.path, 0) }
        let locked = try dir.folder("copy/locked")
        try dir.file("copy/locked/f")
        #expect(chmod(locked.path, 0) == 0 && chflags(locked.path, UInt32(UF_IMMUTABLE)) == 0)
        try HiddenCopy.remove(copy)
        #expect(!exists(copy))
        #expect(info(kept).st_flags & UInt32(UF_IMMUTABLE) != 0 && info(kept).st_mode & 0o777 == 0o400)
    }

    /// What is left can still be made sense of.
    @Test func whatCannotBeRemovedKeepsItsNames() throws {
        let copy = try dir.folder("copy")
        try dir.file("copy/a/b/f")
        let stuck = try StuckFolder(in: try dir.folder("copy/a/b"))
        defer { try? stuck.release() }
        #expect(throws: JobError.self) { try HiddenCopy.remove(copy) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: copy.path) == ["a"])
        #expect(exists(copy.appending(path: "a/b/stuck")))
    }

    @Test func aDriveMountedInACopyIsNotTouched() throws {
        let copy = try dir.folder("copy")
        let mount = try dir.folder("copy/mount")
        guard DiskImage.attach(.hfsPlus, image: dir.url.appending(path: "image.dmg"), mount: mount) else {
            try Test.cancel("No disk image can be made here.")
        }
        defer { DiskImage.detach(mount) }
        let theirs = try dir.file("copy/mount/theirs")
        #expect(throws: JobError.self) { try HiddenCopy.remove(copy) }
        #expect(exists(theirs))
    }

    /// The drive was unplugged: Undo works again once it is back.
    @Test func undoWaitsForADriveThatIsAway() async throws {
        let mount = try dir.folder("drive")
        let image = dir.url.appending(path: "image.dmg")
        guard DiskImage.attach(.hfsPlus, image: image, mount: mount) else {
            try Test.cancel("No disk image can be made here.")
        }
        defer { DiskImage.detach(mount) }
        let (moved, copied) = (try dir.file("drive/moved"), try dir.file("drive/copied"))
        let trash = try dir.folder("Trash")
        let history = UndoHistory(
            store: UndoStore(file: dir.url.appending(path: "undo.json")),
            trash: { try FileManager.default.moveItem(at: $0, to: trash.appending(path: UUID().uuidString)) },
            records: records, gate: TransferGate())
        let (move, copy) = (BatchID(), BatchID())
        let old = dir.url.appending(path: "old")
        let stamp = try #require(FileStamp.read(moved))
        await history.record(move, moves: [UndoMove(original: old, moved: moved, stamp: stamp)])
        let copyStamp = try #require(FileStamp.readOutput(copied))
        await history.record(copy, copies: [UndoCopy(copy: copied, stamp: copyStamp)])
        DiskImage.detach(mount)
        for batch in [move, copy] {
            let result = try #require(await history.undo(batch))
            #expect(result.skipped.map(\.reason) == [.driveAway] && result.canRetry)
            #expect(result.message == "1 item is on a drive that isn't connected; Undo can try again.")
        }
        #expect(DiskImage.attach(image, mount: mount))
        for batch in [move, copy] { #expect(await history.undo(batch)?.skipped.isEmpty == true) }
        #expect(exists(old) && !exists(moved) && !exists(copied))
    }
}
