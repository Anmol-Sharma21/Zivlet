import Darwin
import Foundation
import TestSupport
import Testing

@testable import ZivletActions
@testable import ZivletRuntime

@Suite("Copy and move of accented names to every kind of drive")
struct AccentedMoveTests {
    let dir: TempDir

    init() throws { dir = try TempDir(prefix: "zivlet-accents") }

    private var source: URL {
        get throws {
            let folder = try dir.folder("Caf\u{E9}")
            for name in AccentedNames.all + [AccentedNames.nukta] {
                _ = AccentedNames.makeFile("\(folder.path)/\(name)")
                _ = AccentedNames.makeFolder("\(folder.path)/\(name) d")
                // macOS takes no path above 1,024 bytes, and lists a Hangul syllable with nine.
                _ = AccentedNames.makeFile("\(folder.path)/\(name) d/\(name.prefix(5))")
            }
            return folder
        }
    }

    private func withVolume(_ fileSystem: DiskImage.FileSystem, _ body: (URL) async throws -> Void) async throws {
        let mount = try dir.folder("volume")
        defer { DiskImage.detach(mount) }
        guard DiskImage.attach(fileSystem, image: dir.url.appending(path: "image.dmg"), mount: mount) else {
            try Test.cancel("No \(fileSystem.rawValue) disk image can be made here.")
        }
        try await body(mount)
    }

    @Test(arguments: DiskImage.FileSystem.allCases)
    func aCopyCanBeRemovedWithOtherTools(fileSystem: DiskImage.FileSystem) async throws {
        try await withVolume(fileSystem) { volume in
            for usesRM in [true, false] {
                let plan = try MoveSurvey().plan(items: [source], destination: volume, mode: .copy)
                let report = await MoveExecutor(trash: { _ in }).run(plan)
                #expect(
                    report.failures.isEmpty && report.moved.map(\.target.lastPathComponent) == ["Caf\u{E9}"],
                    "\(report.failures)")
                let copy = try #require(AccentedNames.listing(volume).first)
                let inside = volume.appending(path: copy)
                #expect(try AccentedNames.listing(inside) == AccentedNames.listing(source))
                if usesRM {
                    #expect(try AccentedNames.rmLeaves(copy, in: volume) == [])
                } else {
                    #expect(throws: Never.self) { try FileManager.default.removeItem(at: inside) }
                }
                #expect(try AccentedNames.listing(volume).isEmpty)
            }
        }
    }

    /// Locked in the Finder: the copy is renamed on these drives, and is locked again after that.
    @Test(arguments: DiskImage.FileSystem.allCases)
    func lockedItemsAreCopiedAndStayLocked(fileSystem: DiskImage.FileSystem) async throws {
        let folder = try dir.folder("locked")
        let inner = "\(folder.path)/\u{C9}t\u{E9}"
        let locked = ["\(folder.path)/R\u{E9}sum\u{E9}.txt", "\(inner)/\u{E9}.txt", inner]
        #expect(AccentedNames.makeFolder(inner))
        for path in locked.dropLast() { #expect(AccentedNames.makeFile(path)) }
        for path in locked { #expect(chflags(path, UInt32(UF_IMMUTABLE)) == 0) }
        defer { for path in locked.reversed() { chflags(path, 0) } }
        try await withVolume(fileSystem) { volume in
            let plan = try MoveSurvey().plan(items: [folder], destination: volume, mode: .copy)
            let report = await MoveExecutor(trash: { _ in }).run(plan)
            let copy = try #require(report.moved.first, "\(report.failures)").target
            #expect(try AccentedNames.writtenNames(copy) == ["R\u{E9}sum\u{E9}.txt", "\u{C9}t\u{E9}"])
            for path in locked.dropLast() {
                #expect(Self.isLocked(path))
                #expect(Self.isLocked(copy.path + path.dropFirst(folder.path.count)))
            }
        }
    }

    private static func isLocked(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_flags & UInt32(UF_IMMUTABLE) != 0
    }

    /// The copy stops halfway: nothing hidden stays.
    @Test(arguments: DiskImage.FileSystem.allCases)
    func aFailedCopyLeavesNothing(fileSystem: DiskImage.FileSystem) async throws {
        try await withVolume(fileSystem) { volume in
            let failing = MoveExecutor(
                copy: { _, copy throws(MoveIOError) in
                    _ = AccentedNames.makeFolder(copy.path)
                    for name in AccentedNames.all { _ = AccentedNames.makeFile("\(copy.path)/\(name)") }
                    throw MoveIOError(code: ENOSPC)
                }, trash: { _ in })
            let report = try await failing.run(MoveSurvey().plan(items: [source], destination: volume, mode: .copy))
            #expect(report.failures.count == 1)
            #expect(try AccentedNames.listing(volume).isEmpty)
        }
    }

    @Test(arguments: DiskImage.FileSystem.allCases)
    func aFileMovesOnItsVolumeAndBack(fileSystem: DiskImage.FileSystem) async throws {
        try await withVolume(fileSystem) { volume in
            let target = volume.appending(path: "to", directoryHint: .isDirectory)
            #expect(AccentedNames.makeFolder(target.path))
            for name in AccentedNames.all {
                #expect(AccentedNames.makeFile("\(volume.path)/\(name)"))
                let listed = try #require(AccentedNames.listing(volume).first { $0 != "to" })
                let plan = try MoveSurvey().plan(items: [volume.appending(path: listed)], destination: target)
                let report = await MoveExecutor(trash: { _ in }).run(plan)
                let moved = try #require(report.moved.first, "\(report.failures)")
                #expect(throws: Never.self) { try MoveBack(trash: { _ in }).move(moved.target, to: moved.source) }
                #expect(try AccentedNames.rmLeaves(listed, in: volume) == [])
                #expect(try AccentedNames.listing(volume) == ["to"] && AccentedNames.listing(target).isEmpty)
            }
        }
    }

    @Test func aHiddenCopyThatStaysIsNamed() async throws {
        let place = try dir.folder("place")
        let failing = MoveExecutor(
            copy: { _, copy throws(MoveIOError) in
                _ = AccentedNames.makeFolder(copy.path)
                _ = try? StuckFolder(in: copy)
                throw MoveIOError(code: ENOSPC)
            }, trash: { _ in }, records: HiddenCopyRecords(directory: dir.url.appending(path: "Copies")))
        let report = try await failing.run(MoveSurvey().plan(items: [source], destination: place, mode: .copy))
        let hidden = try #require(AccentedNames.listing(place).first)
        let copy = place.appending(path: hidden, directoryHint: .isDirectory)
        for name in try AccentedNames.listing(copy) { try StuckFolder(at: copy.appending(path: name)).release() }
        let message = try #require(report.failures.first).userMessage(for: .copy)
        #expect(
            message.contains("error 28") && message.contains("hidden copy") && message.contains(hidden), "\(message)")
    }
}
