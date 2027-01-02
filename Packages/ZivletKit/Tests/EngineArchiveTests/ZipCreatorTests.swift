import ArchiveTestSupport
import Darwin
import Foundation
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import EngineArchive

@Suite struct ZipCreatorTests {
    private let dir: TempDir
    private let password = testPassword()

    init() throws { dir = try TempDir(prefix: "zivlet-lock") }

    private func create(
        _ members: [URL], secrets: JobSecrets? = nil, context: ExecutionContext = ExecutionContext()
    ) async throws -> StagedOutput {
        let job = ArchiveCreateJob(members: members)
        let folder = dir.url.appending(path: JobWorkspace.stagingFolderPrefix + "\(job.id)")
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let staged = folder.appending(path: "staged.zip")
        #expect(FileManager.default.createFile(atPath: staged.path, contents: nil))
        return try await ZipCreator().create(
            job, in: JobWorkspace(job: job.id, stagedFile: staged), context: context,
            secrets: secrets ?? JobSecrets(newUser: JobSecret(utf8: password)))
    }

    private func read(_ output: StagedOutput) throws -> [ReadEntry] {
        try readAll(output.url, as: .zip, password: JobSecret(utf8: password))
    }

    /// Everything on disk under `folder`, with when it was changed.
    private func listing(_ folder: URL) throws -> [String] {
        try FileManager.default.subpathsOfDirectory(atPath: folder.path).sorted().map { path in
            var info = stat()
            #expect(lstat(folder.appending(path: path).path, &info) == 0)
            return "\(path) \(info.st_size) \(info.st_mode) \(info.st_mtimespec.tv_sec) \(info.st_mtimespec.tv_nsec)"
        }
    }

    private func photos() throws -> URL {
        try dir.file("Photos/a.txt", String(repeating: "line after line ", count: 5_000))
        try ZipSample.noise.write(to: try dir.folder("Photos/sub").appending(path: "b.bin"))
        try dir.file("Photos/cafe\u{301}.txt", "nfd")
        for clutter in [".DS_Store", "._a.txt", "sub/.DS_Store", "__MACOSX/x"] { try dir.file("Photos/" + clutter) }
        let folder = dir.url.appending(path: "Photos")
        try FileManager.default.createSymbolicLink(
            atPath: folder.path + "/link", withDestinationPath: "sub/b.bin")
        #expect(mkfifo(folder.path + "/pipe", 0o644) == 0)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600, .modificationDate: Date(timeIntervalSince1970: 1_700_000_000)],
            ofItemAtPath: folder.path + "/a.txt")
        return folder
    }

    @Test func aFolderGoesInCleanAndStaysAsItWas() async throws {
        let folder = try photos()
        let before = try listing(folder)
        let output = try await create([folder])
        let entries = try read(output)
        #expect(
            entries.map(\.path) == [
                "Photos/", "Photos/__MACOSX/", "Photos/a.txt", "Photos/caf\u{e9}.txt", "Photos/sub/",
                "Photos/__MACOSX/x", "Photos/sub/b.bin", "Photos/link",
            ])
        #expect(entries.allSatisfy { Array($0.path.utf8) == Array(ArchiveNames.nfc($0.path).utf8) })
        let text = try #require(entries.first { $0.path == "Photos/a.txt" })
        #expect(text.mode == 0o600 && text.modified == 1_700_000_000 && text.isEncrypted)
        #expect(entries.first { $0.path == "Photos/link" }?.link == "sub/b.bin")
        #expect(entries.first { $0.path == "Photos/sub/b.bin" }?.data == ZipSample.noise)
        #expect(
            output.skipped == SkippedItems([.special: 1, .companion: 1]),
            "The pipe and the metadata are told of, Finder's own files are not.")
        #expect(output.byteCount == Int64(try Data(contentsOf: output.url).count) && !output.isTree)
        #expect(try listing(folder) == before)
    }

    /// They may be the user's own: on a Mac's disk nothing else makes them.
    @Test func filesThatLookLikeMetadataAreKeptOrCounted() async throws {
        for name in ["a.txt", "._mine", "__MACOSX/one", "__MACOSX/deep/two", ".DS_Store"] { try dir.file("D/" + name) }
        let output = try await create([dir.url.appending(path: "D")])
        let paths = Set(try read(output).map(\.path))
        #expect(
            paths == ["D/", "D/a.txt", "D/__MACOSX/", "D/__MACOSX/deep/", "D/__MACOSX/deep/two", "D/__MACOSX/one"])
        #expect(output.skipped == SkippedItems([.metadata: 1]))
    }

    @Test func othersReadItAsAES256() async throws {
        let output = try await create([try photos(), try dir.file("note.txt", "a note of some length, to be kept")])
        let zip = try ZipDirectory(output.url)
        for (path, method) in [("Photos/a.txt", 8), ("Photos/sub/b.bin", 0), ("note.txt", 8)] {
            let entry = try #require(zip[path], "\(path)")
            let field = try #require(WinZipAESOracle.Field(entry))
            #expect(entry.isEncrypted && field.strength == 3 && (path == "note.txt" || field.method == method))
        }
        let noise = try #require(zip["Photos/sub/b.bin"])
        #expect(try WinZipAESOracle.decrypt(noise, in: zip, password: password) == ZipSample.noise)
        #expect(try SystemLibarchive.read(output.url, password: password)["Photos/sub/b.bin"] == ZipSample.noise)
    }

    /// From two folders, as a drop from a search's results: nothing is poured together or lost.
    @Test func itemsOfOneNameAllGoIn() async throws {
        let members = [
            try dir.file("x/a.txt", "1"), try dir.file("y/a.txt", "2"), try dir.file("x/D/f", "3"),
            try dir.file("y/D/f", "4"),
        ]
        let entries = try read(
            try await create([members[0], members[1]] + members[2...].map { $0.deletingLastPathComponent() }))
        #expect(entries.map(\.path) == ["a.txt", "a 2.txt", "D/", "D/f", "D 2/", "D 2/f"])
        #expect(entries.filter { $0.kind == .file }.map(\.data) == ["1", "2", "3", "4"].map { Data($0.utf8) })
    }

    /// A ZIP has no place for a Mac's resource fork. A file with nothing else comes out empty, and that is told.
    @Test func aFileThatIsAllResourceForkIsCounted() async throws {
        let (old, plain) = (try dir.file("F/old font", ""), try dir.file("F/a", "x"))
        try dir.file("F/empty", "")
        for url in [old, plain] {
            let fork = Data.noise(600)
            let status = fork.withUnsafeBytes {
                setxattr(url.path, "com.apple.ResourceFork", $0.baseAddress, $0.count, 0, 0)
            }
            #expect(status == 0)
        }
        let output = try await create([old.deletingLastPathComponent()])
        #expect(output.skipped == SkippedItems([.empty: 1]))
    }

    /// A job beside the items, this one too, is not one of them.
    @Test func theStagingFolderIsNotPutIntoItself() async throws {
        try dir.file("keep.txt", "kept")
        let entries = try read(try await create([dir.url]))
        #expect(entries.map(\.path).count == 2 && entries.last?.path.hasSuffix("/keep.txt") == true)
    }

    /// More than the files a process may have open at once (256 in the worker).
    @Test func aDropOfManyItemsKeepsNoneOpen() async throws {
        var members: [URL] = []
        for number in 0..<ArchiveCreateJob.memberCounts.upperBound { members.append(try dir.file("f\(number)", "x")) }
        let flag = CancellationFlag()
        let before = try FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count
        let walks = try members.map { try DiskWalk($0).items(as: "x", limit: 1, flag: flag) }
        #expect(walks.count == 500)
        #expect(try FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count < before + 100)
        #expect(try read(try await create(members)).count == 500)
    }

    /// What is on another volume is not the folder's: it is not copied, and the card says that something was left out.
    @Test func aVolumeMountedInTheFolderIsLeftOutAndCounted() async throws {
        try dir.file("F/a", "x")
        let mount = try dir.folder("F/disk")
        let isMounted = DiskImage.attachFAT(image: dir.url.appending(path: "i.dmg"), mount: mount)
        defer { DiskImage.detach(mount) }
        try #require(isMounted)
        try Data("other".utf8).write(to: mount.appending(path: "b"))
        let output = try await create([dir.url.appending(path: "F")])
        #expect(try read(output).map(\.path) == ["F/", "F/a"])
        #expect(output.skipped == SkippedItems([.special: 1]))
    }

    @Test func linksThatLeadOutAreLeftOutAndCounted() async throws {
        let folder = try dir.folder("F")
        try dir.file("F/a", "x")
        for (name, target) in [("up", "../../etc"), ("root", "/etc/passwd")] {
            try FileManager.default.createSymbolicLink(
                atPath: folder.path + "/" + name, withDestinationPath: target)
        }
        let output = try await create([folder])
        #expect(try read(output).map(\.path) == ["F/", "F/a"])
        #expect(output.skipped == SkippedItems([.link: 2]))
    }

    @Test func whatCannotBeLockedIsRefused() async throws {
        let file = try dir.file("a.txt", "x")
        let empty = try dir.folder("empty")
        await #expect(throws: JobError.unsupportedInput(.nothingToLock)) { try await create([empty]) }
        await #expect(throws: JobError.passwordRequired) { try await create([file], secrets: JobSecrets()) }
        let link = dir.url.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        await #expect(throws: JobError.unsupportedInput(.notAFile)) { try await create([file, link]) }
        await #expect(throws: JobError.unsupportedInput(.unreadable)) {
            try await create([file, dir.url.appending(path: "gone")])
        }
    }

    /// A file that may not be read is an error, never a file that is quietly missing.
    @Test func whatCannotBeReadEndsTheJob() async throws {
        try dir.file("F/open", "x")
        let closed = try dir.file("F/closed", "x")
        #expect(chmod(closed.path, 0) == 0)
        await #expect(throws: JobError.unsupportedInput(.unreadable)) {
            try await create([closed.deletingLastPathComponent()])
        }
    }

    @Test func theDisksLimitAndACancelStopIt() async throws {
        let file = dir.url.appending(path: "b.bin")
        try ZipSample.noise.write(to: file)
        await #expect(throws: JobError.diskFull) {
            try await create([file], context: ExecutionContext(outputByteLimit: 1_000))
        }
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await create([file])
        }
        await #expect(throws: JobError.cancelled) { try await task.value }
    }

    @Test func itSaysHowFarItIs() async throws {
        let fractions = Fractions()
        let file = dir.url.appending(path: "b.bin")
        try Data.noise(3_000_000).write(to: file)
        let sink = ProgressSink(interval: .zero) { fractions.add($0.fraction) }
        _ = try await create([file], context: ExecutionContext(progress: sink))
        #expect(fractions.values.last == 1 && fractions.values.contains { $0 > 0 && $0 < 1 })
    }
}

private final class Fractions: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [Double] = []
    var values: [Double] { lock.withLock { all } }
    func add(_ fraction: Double?) { lock.withLock { all.append(fraction ?? 0) } }
}
