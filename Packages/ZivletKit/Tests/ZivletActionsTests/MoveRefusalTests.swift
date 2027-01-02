import Darwin
import Foundation
import Synchronization
import TestSupport
import Testing
import ZivletCore

@testable import ZivletActions
@testable import ZivletRuntime

/// What a Move between drives does with an original that cannot go to the Trash or be read, and with very many.
@Suite("Moves between drives: refusals, groups and a full disk")
struct MoveRefusalTests {
    private let dir: TempDir
    private let trash: SandboxTrash
    private let folder: URL

    init() throws {
        dir = try TempDir(prefix: "zivlet-refusal")
        trash = try SandboxTrash(in: dir)
        folder = try dir.folder("dst")
    }

    private func plan(_ items: [URL]) throws -> MovePlan {
        try MoveExecutorTests.crossVolume(MoveSurvey().plan(items: items, destination: folder))
    }

    private func executor(
        copy: MoveExecutor.Copy? = nil, flush: @escaping HiddenCopy.Flush = { _ in nil },
        records: HiddenCopyRecords? = nil, gate: TransferGate = TransferGate()
    ) -> MoveExecutor {
        MoveExecutor(
            copy: copy, trash: trash.trash, flush: flush,
            records: records ?? HiddenCopyRecords(directory: dir.url.appending(path: "Copies")), gate: gate)
    }

    private func names(_ folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    /// The lock is the person's wish, and a copy made each time would only pile up.
    @Test(arguments: [false, true]) func aLockedItemIsNotCopied(isOnOneVolume: Bool) async throws {
        let source = try dir.file("src/a")
        defer { chflags(source.path, 0) }
        #expect(chflags(source.path, UInt32(UF_IMMUTABLE)) == 0)
        let plan =
            isOnOneVolume ? try MoveSurvey().plan(items: [source], destination: folder) : try plan([source])
        let report = await executor().run(plan)
        #expect(
            report.failures.map(\.userMessage)
                == ["“a” wasn't moved: it is locked. Unlock it in the Finder's Get Info window first."])
        #expect(try names(folder).isEmpty)
    }

    @Test func anItemThatCannotBeReadSaysSo() async throws {
        let source = try dir.folder("src/f")
        let shut = try dir.folder("src/f/shut")
        defer { chmod(shut.path, 0o700) }
        #expect(chmod(shut.path, 0) == 0)
        let copies = executor(copy: { _, copy throws(MoveIOError) in
            guard mkdir(copy.path, 0o700) == 0, mkdir(copy.path + "/shut", 0o700) == 0 else {
                throw MoveIOError(code: errno)
            }
        })
        let report = await copies.run(try plan([source]))
        #expect(
            report.failures.map(\.userMessage)
                == ["“f” wasn't moved: something in it couldn't be read (error 13)."])
        #expect(try names(folder).isEmpty)
    }

    /// Files must be able to leave a full disk, which takes no record.
    @Test func aRecordThatCannotBeWrittenDoesNotStopTheMove() async throws {
        let source = try dir.file("src/a", "text")
        let full = HiddenCopyRecords(directory: try dir.file("full").appending(path: "Copies"))
        let report = await executor(records: full).run(try plan([source]))
        #expect(report.failures.isEmpty && report.moved.count == 1)
        let failing = executor(
            copy: { _, copy throws(MoveIOError) in
                _ = FileManager.default.createFile(atPath: copy.path, contents: nil)
                throw MoveIOError(code: EIO)
            }, records: full)
        #expect(await failing.run(try plan([try dir.file("src/b")])).failures.count == 1)
        #expect(try names(folder) == ["a"])
    }

    @Test func manySmallFilesAreSavedTogether() async throws {
        let sources = try (0..<40).map { try dir.file("src/\($0)") }
        let groups = Mutex<[Int]>([])
        let progress = Mutex<[Int]>([])
        let run = executor(flush: { [trash] places in
            groups.withLock { $0.append(places.count) }
            // Nothing of a group is in the Trash before it is saved.
            let trashed = (try? FileManager.default.contentsOfDirectory(atPath: trash.folder.path).count) ?? 0
            #expect(trashed == groups.withLock { $0.dropLast().reduce(0, +) })
            return nil
        })
        let report = await run.run(
            try plan(sources), progress: { done, _ in progress.withLock { $0.append(done) } })
        #expect(report.moved.map(\.source) == sources.map(\.standardizedFileURL) && report.failures.isEmpty)
        #expect(groups.withLock { $0.reduce(0, +) } == 40 && groups.withLock(\.count) < 10)
        #expect(progress.withLock(\.self) == Array(1...40))
    }

    /// In the order of the items, each with its own.
    @Test func eachItemOfAGroupHasItsOwnResult() async throws {
        let sources = try ["a", "b", "c", "d"].map { try dir.file("src/\($0)", "old") }
        let run = executor(
            copy: { source, copy throws(MoveIOError) in
                if source.lastPathComponent == "c" { throw MoveIOError(code: EIO) }
                try MoveExecutor.copyTree(source, copy)
            },
            flush: { places in
                let name = places.first?.lastPathComponent
                if name == "a" { try? Data("new".utf8).write(to: sources[0]) }
                return name == "d" ? EIO : nil
            })
        let report = await run.run(try plan(sources))
        #expect(report.moved.map(\.source.lastPathComponent) == ["b"])
        #expect(report.failures.map(\.reason) == [.changedMeanwhile, .copyFailed(errno: EIO), .notSaved])
    }

    /// Those already copied when Zivlet quits are finished, and the one in the midst of it is removed.
    @Test func quittingFinishesTheGroup() async throws {
        let gate = TransferGate()
        let sources = try ["a", "b", "c"].map { try dir.file("src/\($0)") }
        let run = executor(
            copy: { source, copy throws(MoveIOError) in
                try MoveExecutor.copyTree(source, copy)
                guard source.lastPathComponent == "c" else { return }
                Task { await gate.close(within: .zero) }
                while !gate.isClosed { usleep(1000) }
                throw MoveIOError(code: ECANCELED)
            }, gate: gate)
        let report = await run.run(try plan(sources))
        #expect(report.moved.count == 2 && report.cancelled == [sources[2].standardizedFileURL])
        #expect(try names(folder) == ["a", "b"] && names(dir.url.appending(path: "src")) == ["c"])
    }

    /// Someone ejected the drive or removed the copy while others of its group were made.
    @Test func anOriginalStaysWhenItsCopyIsGone() async throws {
        let sources = try ["a", "b"].map { try dir.file("src/\($0)") }
        let run = executor(flush: { places in
            // Another one of that name is not the copy either.
            for place in places where place.lastPathComponent == "a" {
                try? Data("other".utf8).write(to: place, options: .atomic)
            }
            return places.contains { $0.lastPathComponent == "b" && unlink($0.path) != 0 } ? EIO : nil
        })
        let report = await run.run(try plan(sources))
        #expect(
            report.failures.map(\.userMessage) == [
                "“a” wasn't moved: its copy was gone before the original could go to the Trash.",
                "“b” wasn't moved: its copy was gone before the original could go to the Trash.",
            ])
        #expect(try names(dir.url.appending(path: "src")) == ["a", "b"] && names(trash.folder).isEmpty)
    }

    /// The small ones would otherwise wait for it, with both copies there.
    @Test func aLargeItemStartsAfterTheOthersAreFinished() async throws {
        let small = try dir.file("src/small")
        let large = try dir.file("src/large")
        #expect(truncate(large.path, 200_000_000) == 0)
        let steps = Mutex<[String]>([])
        let run = executor(
            copy: { source, copy throws(MoveIOError) in
                steps.withLock { $0.append("copy \(source.lastPathComponent)") }
                _ = FileManager.default.createFile(atPath: copy.path, contents: nil)
                var info = stat()
                guard stat(source.path, &info) == 0, truncate(copy.path, info.st_size) == 0 else {
                    throw MoveIOError(code: errno)
                }
            },
            flush: { places in
                steps.withLock { $0.append("save \(places.map(\.lastPathComponent).joined())") }
                return nil
            })
        let report = await run.run(try plan([small, large]))
        #expect(report.moved.count == 2)
        #expect(steps.withLock(\.self) == ["copy small", "save small", "copy large", "save large"])
    }

    private func undo(
        _ count: Int, flush: @escaping HiddenCopy.Flush = { _ in nil }, prepare: (URL) throws -> Void = { _ in }
    ) async throws -> (UndoResult?, old: URL, volume: URL) {
        let volume = try dir.folder("volume")
        let old = try dir.folder("old")
        guard DiskImage.attach(.hfsPlus, image: dir.url.appending(path: "image.dmg"), mount: volume) else {
            try Test.cancel("No disk image can be made here.")
        }
        let history = UndoHistory(
            store: UndoStore(file: dir.url.appending(path: "undo.json")), trash: trash.trash, flush: flush,
            records: HiddenCopyRecords(directory: dir.url.appending(path: "Copies")), gate: TransferGate())
        let moves = try (0..<count).map { number in
            let moved = try dir.file("volume/\(number)")
            let stamp = try #require(FileStamp.read(moved))
            try prepare(moved)
            return UndoMove(original: old.appending(path: "\(number)"), moved: moved, stamp: stamp)
        }
        let batch = BatchID()
        await history.record(batch, moves: moves)
        return (await history.undo(batch), old, volume)
    }

    @Test func undoOfManySmallFilesSavesThemTogether() async throws {
        defer { DiskImage.detach(dir.url.appending(path: "volume")) }
        let groups = Mutex<[Int]>([])
        let (result, old, _) = try await undo(
            40,
            flush: { places in
                groups.withLock { $0.append(places.count) }
                return nil
            })
        #expect(result?.message == "Moved back." && result?.restored.count == 40)
        #expect(groups.withLock { $0.reduce(0, +) } == 40 && groups.withLock(\.count) < 10)
        #expect(try names(old).count == 40)
    }

    @Test func undoKeepsAnItemWhoseCopyIsGone() async throws {
        defer { DiskImage.detach(dir.url.appending(path: "volume")) }
        let (result, old, volume) = try await undo(
            1,
            flush: { places in
                for place in places { unlink(place.path) }
                return nil
            })
        #expect(result?.restored == [] && result?.canRetry == true)
        #expect(try names(old).isEmpty && names(volume).contains("0"))
    }

    @Test func undoLeavesALockedItem() async throws {
        let volume = dir.url.appending(path: "volume")
        defer { DiskImage.detach(volume) }
        let (result, old, _) = try await undo(
            1, prepare: { #expect(chflags($0.path, UInt32(UF_IMMUTABLE)) == 0) })
        #expect(
            result?.message == "1 item is locked, so it was left in place; Undo can try again once it is unlocked.")
        #expect(result?.canRetry == true)
        #expect(try names(old).isEmpty)
    }

    @Test func undoOfAFolderThatCannotBeReadSaysSo() async throws {
        let copy = try dir.folder("dst/f")
        let shut = try dir.folder("dst/f/shut")
        defer { chmod(shut.path, 0o700) }
        let history = UndoHistory(
            store: UndoStore(file: dir.url.appending(path: "undo.json")), trash: trash.trash)
        let batch = BatchID()
        let stamp = try #require(FileStamp.readOutput(copy))
        await history.record(batch, copies: [UndoCopy(copy: copy, stamp: stamp)])
        #expect(chmod(shut.path, 0) == 0)
        #expect(await history.undo(batch)?.message == "1 item couldn't be read, so it was left in place.")
    }
}
