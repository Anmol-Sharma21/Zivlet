import Darwin
import Foundation
import Synchronization
import TestSupport
import Testing
import ZivletCore

@testable import ZivletActions
@testable import ZivletRuntime

/// A Move, Copy to… or Undo loses nothing: not what someone saves meanwhile, not when Zivlet quits in the midst of it,
/// not what the other drive cannot hold.
@Suite("Moves that are interrupted, or that a drive cannot hold")
struct MoveSafetyTests {
    private let dir: TempDir
    private let trash: SandboxTrash
    private let records: HiddenCopyRecords
    private let history: UndoHistory
    private let gate = TransferGate()

    init() throws {
        dir = try TempDir(prefix: "zivlet-safety")
        trash = try SandboxTrash(in: dir)
        records = HiddenCopyRecords(directory: dir.url.appending(path: "Copies"))
        history = UndoHistory(
            store: UndoStore(file: dir.url.appending(path: "undo.json")), trash: trash.trash, records: records,
            gate: gate)
    }

    private func executor(copy: MoveExecutor.Copy? = nil, flush: @escaping HiddenCopy.Flush = { _ in nil })
        -> MoveExecutor
    { MoveExecutor(copy: copy, trash: trash.trash, flush: flush, records: records, gate: gate) }

    private func plan(_ items: [URL], to folder: URL, copies: Bool = false) throws -> MovePlan {
        let plan = try MoveSurvey().plan(items: items, destination: folder, mode: copies ? .copy : .move)
        return copies ? plan : MoveExecutorTests.crossVolume(plan)
    }

    private func onVolume(_ fileSystem: DiskImage.FileSystem, _ body: (URL) async throws -> Void) async throws {
        let mount = try dir.folder("volume")
        defer { DiskImage.detach(mount) }
        guard DiskImage.attach(fileSystem, image: dir.url.appending(path: "image.dmg"), mount: mount) else {
            try Test.cancel("No \(fileSystem.rawValue) disk image can be made here.")
        }
        try await body(mount)
    }

    private func text(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }

    private func mode(_ url: URL) -> mode_t {
        var info = stat()
        return lstat(url.path, &info) == 0 ? info.st_mode & 0o777 : 0
    }

    private func flags(_ url: URL) -> UInt32 {
        var info = stat()
        return lstat(url.path, &info) == 0 ? info.st_flags : 0
    }

    @Test func anOriginalChangedMeanwhileStays() async throws {
        let source = try dir.file("src/a", "old text")
        let folder = try dir.folder("dst")
        let run = executor(flush: { _ in
            try? Data("new text".utf8).write(to: source)
            return nil
        })
        let report = await run.run(try plan([source], to: folder))
        #expect(report.failures == [MoveFailure(url: source, reason: .changedMeanwhile)] && report.moved.isEmpty)
        #expect(try text(source) == "new text" && text(folder.appending(path: "a")) == "old text")
        #expect(
            report.failures.first?.userMessage
                == "“a” changed while it was being copied, so the original stays and has the newer changes.")
    }

    @Test func anOriginalStaysUntilTheCopyIsSaved() async throws {
        let source = try dir.file("src/a", "text")
        let report = await executor(flush: { _ in EIO }).run(try plan([source], to: try dir.folder("dst")))
        #expect(report.failures == [MoveFailure(url: source, reason: .notSaved)])
        #expect(try text(source) == "text")
    }

    @Test(arguments: [DiskImage.FileSystem.exFAT, .fat32])
    func aResourceForkIsNamed(fileSystem: DiskImage.FileSystem) async throws {
        try await onVolume(fileSystem) { volume in
            let alone = try dir.file("src/alone")
            let inside = try dir.file("src/folder/inside")
            for file in [alone, inside] {
                #expect(setxattr(file.path, XATTR_RESOURCEFORK_NAME, "fork", 4, 0, 0) == 0)
            }
            let items = [alone, inside.deletingLastPathComponent()]
            let report = await executor().run(try plan(items, to: volume))
            #expect(
                report.failures.map(\.userMessage) == [
                    "“alone” wasn't moved: it has a resource fork, and this drive can't store one.",
                    "“folder” wasn't moved: “inside” in it has a resource fork, and this drive can't store one.",
                ])
            #expect(report.failures.first?.userMessage(for: .copy).hasPrefix("“alone” wasn't copied: ") == true)
            #expect(try AccentedNames.listing(volume).filter { $0.hasPrefix(HiddenCopy.prefix) }.isEmpty)
            #expect(items.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        }
    }

    @Test(arguments: [false, true]) func aLockedItemIsCopiedAndStaysLocked(isFolder: Bool) async throws {
        let source = isFolder ? try dir.folder("src/a") : try dir.file("src/a", "text")
        if isFolder { try dir.file("src/a/f") }
        let copied = try dir.folder("dst").appending(path: "a")
        defer { for item in [source, copied] { chflags(item.path, 0) } }
        #expect(chflags(source.path, UInt32(UF_IMMUTABLE)) == 0)
        let report = await executor().run(
            try plan([source], to: copied.deletingLastPathComponent(), copies: true))
        #expect(report.failures.isEmpty && report.moved.count == 1)
        #expect([source, copied].allSatisfy { flags($0) & UInt32(UF_IMMUTABLE) != 0 })
    }

    @Test(arguments: [DiskImage.FileSystem.exFAT, .fat32])
    func permissionsComeBackFromADriveWithoutAny(fileSystem: DiskImage.FileSystem) async throws {
        try await onVolume(fileSystem) { volume in
            let folder = try dir.folder("src/f")
            let modes: [String: mode_t] = ["plain": 0o644, "tool": 0o755, "own": 0o600, "read": 0o444]
            for (name, mode) in modes { #expect(chmod(try dir.file("src/f/\(name)").path, mode) == 0) }
            let alone = try dir.file("src/alone")
            #expect(chmod(alone.path, 0o640) == 0 && chmod(folder.path, 0o750) == 0)
            let report = await executor().run(try plan([folder, alone], to: volume))
            let batch = BatchID()
            let moves = try report.moved.map { item in
                UndoMove(original: item.source, moved: item.target, stamp: try #require(item.stamp), modes: item.modes)
            }
            await history.record(batch, moves: moves)
            let result = try #require(await history.undo(batch))
            #expect(result.message == "Moved back." && result.restored.count == 2)
            #expect(mode(alone) == 0o640 && mode(folder) == 0o750)
            for (name, expected) in modes { #expect(mode(folder.appending(path: name)) == expected, "\(name)") }
        }
    }

    /// These drives keep the lock of a file but not that of a folder.
    @Test(arguments: [DiskImage.FileSystem.exFAT, .fat32])
    func locksInAFolderComeBack(fileSystem: DiskImage.FileSystem) async throws {
        try await onVolume(fileSystem) { volume in
            let folder = try dir.folder("src/f")
            let locked = try [dir.folder("src/f/locked"), dir.file("src/f/locked/file")]
            let trashed = dir.url.appending(path: "Trash")
            defer { _ = try? HiddenCopy.remove(folder) }
            defer { _ = try? HiddenCopy.remove(trashed) }
            for item in locked.reversed() { #expect(chflags(item.path, UInt32(UF_IMMUTABLE)) == 0) }
            let report = await executor().run(try plan([folder], to: volume))
            let moved = try #require(report.moved.first, "\(report.failures)")
            let stamp = try #require(moved.stamp)
            let batch = BatchID()
            await history.record(
                batch, moves: [UndoMove(original: folder, moved: moved.target, stamp: stamp, modes: moved.modes)])
            _ = await history.undo(batch)
            #expect(locked.map { flags($0) & UInt32(UF_IMMUTABLE) != 0 } == [true, true])
            #expect(flags(folder) & UInt32(UF_IMMUTABLE) == 0)
        }
    }

    /// The copy is known before it is there, so that a crash leaves nothing behind.
    @Test func aCopyIsRecordedBeforeItIsMade() async throws {
        let source = try dir.file("src/a", "text")
        let seen = Mutex<[URL]>([])
        let run = executor(copy: { [records] _, copy throws(MoveIOError) in
            seen.withLock { $0 = records.all().map(\.copy) }
            #expect(!FileManager.default.fileExists(atPath: copy.path))
            throw MoveIOError(code: ENOSPC)
        })
        _ = await run.run(try plan([source], to: try dir.folder("dst")))
        #expect(seen.withLock { $0.map { $0.lastPathComponent.hasPrefix(HiddenCopy.prefix) } } == [true])
        #expect(records.all().isEmpty)
    }

    /// Within the item, and what had been moved can be undone.
    @Test func quittingStopsTheCopyAndKeepsTheUndo() async throws {
        let sources = try ["a", "b", "c"].map { try dir.file("src/\($0)", $0) }
        let folder = try dir.folder("dst")
        let run = executor(copy: { [gate] source, copy throws(MoveIOError) in
            if source.lastPathComponent == "b" { Task { await gate.close(within: .zero) } }
            while source.lastPathComponent == "b", !gate.isClosed { usleep(1000) }
            if let failure = HiddenCopy.make(copy, of: source, isStopped: { gate.isClosed }) {
                throw MoveIOError(code: failure.code)
            }
        })
        let report = await run.run(try plan(sources, to: folder))
        #expect(report.moved.map(\.source.lastPathComponent) == ["a"] && report.failures.isEmpty)
        #expect(report.cancelled.map(\.lastPathComponent) == ["b", "c"])
        #expect(try AccentedNames.listing(folder) == ["a"] && records.all().isEmpty)
        #expect(await gate.close(within: .seconds(5)))
        #expect(await run.run(try plan([sources[2]], to: folder)).cancelled.count == 1)
    }

    @Test func quittingWaitsForARunningMove() async throws {
        #expect(gate.enter())
        #expect(await !gate.close(within: .milliseconds(120)))
        gate.leave()
        #expect(await gate.close(within: .seconds(5)) && !gate.enter())
    }

    /// Each slow item is in the history on the disk before the next one starts.
    @Test @MainActor func theUndoIsWrittenItemByItem() async throws {
        let rig = try ServiceRig()
        let sources = try ["a", "b"].map { try rig.dir.file("src/\($0)", $0) }
        let store = UndoStore(file: rig.dir.url.appending(path: "undo.json"))
        let seen = Mutex<[Int]>([])
        let slow = MoveExecutor(rename: { source, target in
            seen.withLock { $0.append(store.load().entries.first?.moves.count ?? 0) }
            usleep(300_000)
            return MoveExecutor.renameExclusive(source, target)
        })
        let service = ActionService(
            folders: rig.folders, executor: slow, undoHistory: rig.history, nextTurn: {})
        let (result, _) = await service.moveReporting(sources)
        #expect(seen.withLock(\.self) == [0, 1])
        let entries = store.load().entries
        #expect(entries.map(\.moves.count) == [2] && result.undo == entries.first?.batch)
    }

    /// The folder's own inode, size and date say nothing about what is in it.
    @Test(arguments: [false, true]) @MainActor func aCopiedFolderWithChangesStays(isEdited: Bool) async throws {
        let rig = try ServiceRig()
        try rig.dir.file("src/f/inner/text", "old text")
        let (result, report) = await rig.service.copyReporting([rig.dir.url.appending(path: "src/f")])
        let copy = try #require(report?.moved.first?.target)
        if isEdited { try Data("new text".utf8).write(to: copy.appending(path: "inner/text")) }
        let batch = try #require(result.undo)
        let undone = try #require(await rig.history.undo(batch))
        #expect(undone.skipped.map(\.reason) == (isEdited ? [.changed] : []))
        #expect(FileManager.default.fileExists(atPath: copy.path) == isEdited)
    }
}
