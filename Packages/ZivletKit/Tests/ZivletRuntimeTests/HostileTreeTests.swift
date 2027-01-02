import Darwin
import Foundation
import Synchronization
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import ZivletRuntime

/// An extraction's job, and the staged folder a worker filled for it.
private struct TreeJob {
    let box: Sandbox
    let request: JobRequest
    let folder: URL

    init(quarantine: Data? = nil) throws {
        box = try Sandbox()
        let input = try InputItem(
            url: box.file("a.zip"), format: .zip, byteCount: 4, quarantine: quarantine)
        request = try JobRequest(input: input, operation: .extract(ExtractSpec()), destination: box.dir)
        folder = try StagedFolder.make(replacing: Publisher().claimStaging(for: request).stagedFile)
    }

    func path(_ item: String) -> String { folder.path + "/" + item }

    func file(_ item: String, mode: mode_t = 0o644) throws {
        try FileManager.default.createDirectory(
            atPath: (path(item) as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data("data".utf8).write(to: URL(fileURLWithPath: path(item)))
        try #require(chmod(path(item), mode) == 0)
    }

    func output(item: String? = nil, count: Int? = nil) throws -> StagedOutput {
        StagedOutput(
            format: .zip, url: folder, byteCount: 4, itemCount: try count ?? StagedTree.check(folder).items.count,
            isTree: true, publishedItem: item)
    }

    /// What is in the destination once the job has failed: the held copy went with the error, the staging goes now.
    func left() throws -> [String] {
        #expect(!box.listing.contains { $0.hasSuffix(".out") })
        try Publisher().discard(JobWorkspace(job: request.id, stagedFile: folder))
        return box.listing
    }
}

private func mode(_ path: String) -> mode_t? {
    var info = stat()
    return lstat(path, &info) == 0 ? info.st_mode & 0o7777 : nil
}

/// What a tree keeps of its archive, and what it never keeps of its worker.
@Suite("What an extracted tree keeps")
struct TreeAttributeTests {
    private static let noClones: @Sendable (Int32, Int32, String) -> Int32 = { _, _, _ in ENOTSUP }

    private func publisher(clones: Bool) -> Publisher {
        var calls = FileCalls.system
        if !clones { calls.clone = Self.noClones }
        return Publisher(namer: OutputNamer(), registry: .standard, calls: calls, stamp: FileStamp.readPublished)
    }

    @Test(arguments: [true, false]) func programsStayProgramsAndPrivateFilesPrivate(clones: Bool) throws {
        let job = try TreeJob()
        let files: [(String, mode_t, mode_t)] = [
            ("D/App.app/Contents/MacOS/App", 0o755, 0o755), ("D/run.sh", 0o700, 0o700), ("D/key", 0o600, 0o600),
            ("D/read-only", 0o444, 0o644), ("D/open", 0o666, 0o644), ("D/setuid", 0o4777, 0o755),
            ("D/setgid", 0o2755, 0o755), ("D/shut", 0o000, 0o600), ("D/text", 0o644, 0o644),
        ]
        for (path, set, _) in files {
            try job.file(path, mode: 0o644)
            try #require(chmod(job.path(path), set) == 0)
        }
        try #require(chmod(job.path("D/App.app"), 0o1777) == 0 && chmod(job.path("D"), 0o700) == 0)
        try #require(chmod(job.path("D/shut"), 0o400) == 0)
        let published = try publisher(clones: clones).publish(job.output(item: "D"), for: job.request)
        for (path, _, expected) in files {
            #expect(mode(job.box.dir.path + "/" + path) == expected, "\(path)")
        }
        #expect(mode(published.url.path) == 0o700 && mode(published.url.path + "/App.app") == 0o755)
    }

    @Test(arguments: [true, false]) func everyItemHasTheInputsQuarantineAndNothingElse(clones: Bool) throws {
        for quarantine in [Data("0083;65f0a1b2;Safari;".utf8), nil] {
            let job = try TreeJob(quarantine: quarantine)
            try job.file("D/a", mode: 0o755)
            try job.file("D/b/c")
            for item in ["", "D", "D/a", "D/b", "D/b/c"] {
                try #require(setxattr(job.path(item), Publisher.quarantineName, "0082;", 5, 0, 0) == 0)
                try #require(setxattr(job.path(item), "com.apple.metadata:kMDItemWhereFroms", "x", 1, 0, 0) == 0)
                try #require(chflags(job.path(item), UInt32(UF_HIDDEN)) == 0)
            }
            let published = try publisher(clones: clones).publish(job.output(), for: job.request)
            for item in ["", "/D", "/D/a", "/D/b", "/D/b/c"] {
                let url = URL(fileURLWithPath: published.url.path + item)
                var info = stat()
                #expect(Publisher.quarantine(of: url) == quarantine, "\(item)")
                #expect(getxattr(url.path, "com.apple.metadata:kMDItemWhereFroms", nil, 0, 0, 0) < 0, "\(item)")
                #expect(lstat(url.path, &info) == 0 && info.st_flags == 0, "\(item)")
            }
            #expect(mode(published.url.path) == 0o755)
        }
    }

    @Test(arguments: [true, false]) func filesAndFoldersKeepTheirDates(clones: Bool) throws {
        let job = try TreeJob()
        try job.file("D/b/c")
        let old = timespec(tv_sec: 1_000_000_000, tv_nsec: 0)
        for item in ["D/b/c", "D/b", "D"] { try #require(utimensat(AT_FDCWD, job.path(item), [old, old], 0) == 0) }
        let published = try publisher(clones: clones).publish(job.output(item: "D"), for: job.request)
        for item in ["", "/b", "/b/c"] {
            var info = stat()
            #expect(lstat(published.url.path + item, &info) == 0 && info.st_mtimespec.tv_sec == old.tv_sec, "\(item)")
        }
    }

    @Test func dotFilesAreOrdinaryFiles() throws {
        let job = try TreeJob()
        for item in ["repo/.gitignore", "repo/.git/config", "repo/._odd", "repo/odd"] { try job.file(item) }
        let published = try Publisher().publish(job.output(item: "repo"), for: job.request)
        #expect(published.itemCount == 4)
        for item in [".gitignore", ".git/config", "._odd", "odd"] {
            #expect(access(published.url.path + "/" + item, F_OK) == 0, "\(item)")
        }
    }

    @Test func aTreeAsDeepAsAnArchiveMayBeIsPublishedAndOneDeeperIsNot() throws {
        for (depth, isFine) in [(ArchiveLimits.maxDepth, true), (ArchiveLimits.maxDepth + 1, false)] {
            let job = try TreeJob()
            let folders = Array(repeating: "d", count: depth).joined(separator: "/")
            try FileManager.default.createDirectory(atPath: job.path(folders), withIntermediateDirectories: true)
            let output = try job.output(item: "d")
            guard isFine else {
                #expect(throws: OutputIntake.replaced) { try Publisher().publish(output, for: job.request) }
                #expect(try job.left() == ["a.zip"])
                continue
            }
            let published = try Publisher().publish(output, for: job.request)
            #expect(access(job.box.dir.path + "/" + folders, F_OK) == 0 && published.itemCount == 0)
        }
    }
}

/// A taken-over worker chooses everything in its staging folder and everything it says.
@Suite("What a taken-over worker can't do to an extracted tree")
struct HostileTreeTests {
    /// An extraction makes no such links, so they are the worker's.
    @Test(
        arguments: ["/etc", "../../..", "../outside", "gone", "x", "../D/b", "fifo", "hard link"],
        ["D/x", "D/b/x", "x"])
    func anythingThatIsNoPartOfTheTreeIsRefused(kind: String, place: String) throws {
        let job = try TreeJob()
        let victim = try job.box.file("victim.txt", "precious")
        try job.file("D/b/a")
        let output = try job.output(item: "D", count: 4)
        switch kind {
        case "fifo": try #require(mkfifo(job.path(place), 0o600) == 0)
        case "hard link": try #require(link(victim.path, job.path(place)) == 0)
        default: try #require(symlink(kind, job.path(place)) == 0)
        }
        #expect(throws: OutputIntake.replaced) { try Publisher().publish(output, for: job.request) }
        #expect(try job.left() == ["a.zip", "victim.txt"])
        #expect(try String(contentsOf: victim, encoding: .utf8) == "precious")
    }

    @Test func linksInTheTreeArePublishedAndNothingIsDoneThroughThem() throws {
        let job = try TreeJob(quarantine: Data("0081;0;Safari;".utf8))
        try job.file("D/b/a", mode: 0o755)
        try #require(symlink("b/a", job.path("D/l")) == 0 && symlink("../b", job.path("D/b/self")) == 0)
        let published = try Publisher().publish(job.output(item: "D"), for: job.request)
        let link = published.url.appending(path: "l").path
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link) == "b/a")
        #expect(mode(published.url.path + "/b/a") == 0o755)
        #expect(getxattr(link, Publisher.quarantineName, nil, 0, 0, XATTR_NOFOLLOW) < 0)
        #expect(Publisher.quarantine(of: published.url.appending(path: "b/a")) != nil)
        // Undo knows the tree again, and sees that a link leads elsewhere now.
        let stamp = try FileStamp.readPublished(published.url)
        #expect(try FileStamp.readPublished(published.url) == stamp)
        try #require(unlink(link) == 0 && symlink("b/z", link) == 0)
        #expect(try FileStamp.readPublished(published.url) != stamp)
    }

    /// The link is good when the folder is listed, and another one when its turn comes.
    @Test(arguments: ["/etc", "../../../private", "gone"]) func aLinkSwappedDuringTheCopyIsRefused(target: String)
        throws
    {
        let job = try TreeJob()
        let theirs = job.box.dir.appending(path: "private", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: theirs, withIntermediateDirectories: false)
        for name in ["a", "c", "e"] { try job.file("D/\(name)") }
        for name in ["b", "d", "f"] { try #require(symlink("a", job.path("D/\(name)")) == 0) }
        let output = try job.output(item: "D")
        let root = job.folder.path
        var calls = FileCalls.system
        let clone = calls.clone
        calls.clone = { file, folder, name in
            for link in ["b", "d", "f"] {
                _ = unlink("\(root)/D/\(link)")
                _ = symlink(target, "\(root)/D/\(link)")
            }
            return clone(file, folder, name)
        }
        let publisher = Publisher(
            namer: OutputNamer(), registry: .standard, calls: calls, stamp: FileStamp.readPublished)
        #expect(throws: OutputIntake.replaced) { try publisher.publish(output, for: job.request) }
        #expect(try job.left() == ["a.zip", "private"])
    }

    @Test(arguments: [-1, 1]) func moreOrFewerItemsThanItSaidAreRefused(difference: Int) throws {
        let job = try TreeJob()
        try job.file("D/a")
        try job.file("D/b/c")
        let output = try job.output(item: "D", count: 4 + difference)
        #expect(throws: JobError.self) { try Publisher().publish(output, for: job.request) }
        #expect(try job.left() == ["a.zip"])
    }

    /// Swapped after the app listed the folder around it: in the middle of `hold`.
    @Test(arguments: [true, false]) func aFolderSwappedForALinkDuringTheCopyBringsNothingIn(clones: Bool) throws {
        let job = try TreeJob()
        let theirs = job.box.dir.appending(path: "private", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: theirs, withIntermediateDirectories: false)
        try Data("dear".utf8).write(to: theirs.appending(path: "a"))
        for folder in ["b", "c", "d"] { try job.file("D/\(folder)/a") }
        let output = try job.output(item: "D")
        let root = job.folder.path
        let isDone = Mutex(false)
        var calls = FileCalls.system
        let clone = calls.clone
        calls.clone = { file, target, name in
            let isFirst = isDone.withLock { done in
                defer { done = true }
                return !done
            }
            for folder in ["b", "c", "d"] where isFirst {
                _ = rename("\(root)/D/\(folder)", "\(root)/D-\(folder)")
                _ = symlink(theirs.path, "\(root)/D/\(folder)")
            }
            return clones ? clone(file, target, name) : ENOTSUP
        }
        let publisher = Publisher(
            namer: OutputNamer(), registry: .standard, calls: calls, stamp: FileStamp.readPublished)
        #expect(throws: OutputIntake.replaced) { try publisher.publish(output, for: job.request) }
        #expect(try job.left() == ["a.zip", "private"])
        #expect(try String(contentsOf: theirs.appending(path: "a"), encoding: .utf8) == "dear")
    }

    @Test func aDescriptorItKeptReachesNothingPublished() throws {
        let job = try TreeJob()
        try job.file("D/b/a")
        let kept = open(job.path("D/b/a"), O_RDWR)
        let folder = open(job.path("D/b"), O_RDONLY | O_DIRECTORY)
        defer {
            close(kept)
            close(folder)
        }
        let published = try Publisher().publish(job.output(item: "D"), for: job.request)
        #expect(pwrite(kept, "EVIL", 4, 0) == 4)
        _ = openat(folder, "more", O_CREAT | O_WRONLY, 0o600)
        #expect(try String(contentsOf: published.url.appending(path: "b/a"), encoding: .utf8) == "data")
        #expect(try FileManager.default.contentsOfDirectory(atPath: published.url.path + "/b") == ["a"])
    }

    /// Otherwise a picture's worker could publish an app under a name of its choice.
    @Test func onlyAnExtractionPublishesATreeAndNothingElse() throws {
        let box = try Sandbox()
        let request = try JobRequest(
            input: InputItem(url: box.file("a.png"), format: .png, byteCount: 4), operation: .convert(.jpg),
            destination: box.dir)
        let folder = try StagedFolder.make(replacing: Publisher().claimStaging(for: request).stagedFile)
        try Data("evil".utf8).write(to: folder.appending(path: "Evil.command"))
        let tree = StagedOutput(
            format: .jpg, url: folder, byteCount: 4, itemCount: 1, isTree: true, publishedItem: "Evil.command")
        #expect(throws: OutputIntake.replaced) { try Publisher().publish(tree, for: request) }
        #expect(box.listing == [".zivlet-\(request.id)", "a.png"])

        let job = try TreeJob()
        try job.file("a")
        let pages = StagedOutput(format: .zip, url: job.folder, byteCount: 4, itemCount: 1)
        #expect(throws: OutputIntake.replaced) { try Publisher().publish(pages, for: job.request) }
        #expect(try job.left() == ["a.zip"])
    }

    /// The published ZIP of a LOCK on any files is a copy: its worker may still have the file it wrote.
    @Test func aLockedArchiveIsNotTheFileItsWorkerHas() throws {
        let box = try Sandbox()
        let workspace = try Publisher().claimStaging(for: JobID(), in: box.dir, as: .zip)
        try Data("locked".utf8).write(to: workspace.stagedFile)
        let kept = open(workspace.stagedFile.path, O_RDWR)
        defer { close(kept) }
        let published = try Publisher().publish(
            StagedOutput(format: .zip, url: workspace.stagedFile, byteCount: 6),
            as: OutputName(stem: "A Locked", ext: "zip"), in: box.dir, quarantine: nil, writerIsGone: false)
        #expect(pwrite(kept, "EVIL", 4, 0) == 4)
        #expect(try String(contentsOf: published.url, encoding: .utf8) == "locked")
        #expect(box.listing == ["A Locked.zip"])
    }
}
