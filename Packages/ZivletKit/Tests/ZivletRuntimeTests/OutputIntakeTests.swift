import Darwin
import Foundation
import Synchronization
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import ZivletRuntime

/// Taking an output out of the worker's folder on volumes that lack this or that, and by other rules.
@Suite("The app takes an output into its own folder")
struct OutputIntakeTests {
    private static let noClones: @Sendable (Int32, Int32, String) -> Int32 = { _, _, _ in ENOTSUP }

    private func publisher(_ change: (inout FileCalls) -> Void) -> Publisher {
        var calls = FileCalls.system
        change(&calls)
        return Publisher(namer: OutputNamer(), registry: .standard, calls: calls, stamp: FileStamp.readPublished)
    }

    private func staged(_ box: Sandbox, _ contents: String = "output") throws -> (JobRequest, StagedOutput) {
        try box.file("a.png")
        let request = try box.request("a.png", .png, to: .jpg, quarantine: Data("0083;1;Safari;".utf8))
        return (request, try box.staged(request, publisher: Publisher(), contents: contents))
    }

    @Test func whereAVolumeHasNoClonesTheBytesAreCopied() throws {
        let box = try Sandbox()
        let contents = String(repeating: "0123456789abcdef", count: 600_000)  // More than two chunks.
        let (request, output) = try staged(box, contents)
        let descriptor = open(output.url.path, O_RDWR)
        defer { close(descriptor) }
        let published = try publisher { $0.clone = Self.noClones }.publish(output, for: request)
        #expect(pwrite(descriptor, "EVIL", 4, 0) == 4)
        #expect(try String(contentsOf: published.url, encoding: .utf8) == contents)
        #expect(Publisher.quarantine(of: published.url) == request.quarantine && box.listing == ["a.jpg", "a.png"])
    }

    @Test func aWriterThatIsGoneNeedsNoCopy() throws {
        let box = try Sandbox()
        let (request, output) = try staged(box)
        var before = stat()
        try #require(lstat(output.url.path, &before) == 0 && chmod(output.url.path, 0o777) == 0)
        try #require(setxattr(output.url.path, "com.example.left", "x", 1, 0, 0) == 0)
        let publisher = publisher { $0.clone = Self.noClones }
        let held = try publisher.hold(output, for: request, writerIsGone: true)
        let published = try publisher.publish(held, for: request)
        #expect(published.fileID == before.st_ino)
        var info = stat()
        #expect(lstat(published.url.path, &info) == 0 && info.st_mode & 0o133 == 0)
        #expect(getxattr(published.url.path, "com.example.left", nil, 0, 0, 0) < 0)
    }

    @Test func aCopyNeedsTheRoomForIt() throws {
        let box = try Sandbox()
        let (request, output) = try staged(box)
        let publisher = publisher {
            $0.clone = Self.noClones
            $0.freeBytes = { _ in 5 }
        }
        #expect(throws: JobError.diskFull) { try publisher.hold(output, for: request) }
        #expect(box.listing == [".zivlet-\(request.id)", "a.png"])
    }

    @Test func aCancelStopsTheCopy() async throws {
        let box = try Sandbox()
        let (request, output) = try staged(box)
        let publisher = publisher { $0.clone = Self.noClones }
        let result = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return Result { try publisher.hold(output, for: request) }
        }.value
        #expect(throws: JobError.cancelled) { try result.get() }
        #expect(box.listing == [".zivlet-\(request.id)", "a.png"])
    }

    /// Network shares; we have none to test on (LOW 6).
    @Test(arguments: [true, false]) func aVolumeWithoutModesOrFlagsKeepsAGoodConversion(_ writerIsGone: Bool) throws {
        let box = try Sandbox()
        let (request, output) = try staged(box)
        try #require(setxattr(output.url.path, "com.example.left", "x", 1, 0, 0) == 0)
        let publisher = publisher {
            $0.clone = Self.noClones
            $0.setMode = { _, _ in ENOTSUP }
            $0.setFlags = { _, _ in ENOTSUP }
            if !writerIsGone { $0.removeAttribute = { _, _ in ENOTSUP } }
        }
        let held = try publisher.hold(output, for: request, writerIsGone: writerIsGone)
        let published = try publisher.publish(held, for: request)
        #expect(try String(contentsOf: published.url, encoding: .utf8) == "output")
        #expect(getxattr(published.url.path, "com.example.left", nil, 0, 0, 0) < 0)
    }

    /// The writer's own file with an attribute that can't be taken off is not safe.
    @Test func anAttributeThatStaysKeepsTheFileFromBeingPublished() throws {
        let box = try Sandbox()
        let (request, output) = try staged(box)
        try #require(setxattr(output.url.path, "com.example.left", "x", 1, 0, 0) == 0)
        let publisher = publisher { $0.removeAttribute = { _, _ in ENOTSUP } }
        #expect(throws: JobError.publishFailed(errno: ENOTSUP)) { try publisher.hold(output, for: request) }
    }

    // MARK: Trees, as the archive tools make them

    private static let tree = OutputIntake.Rules(maxDepth: 4, maxItems: 10, allowsLinks: true, keepsPermissions: true)

    private func tree(_ box: Sandbox, rules: OutputIntake.Rules, _ fill: (URL) throws -> Void) throws -> URL {
        let folder = try StagedFolder.make(for: Publisher().claimStaging(for: box.request("a.png", .png, to: .jpg)))
        try fill(folder)
        return try Publisher().hold(folder, format: .jpg, rules: rules, way: .copied, quarantine: nil).url
    }

    private func nested(_ root: URL, _ path: String) throws {
        try FileManager.default.createDirectory(at: root.appending(path: path), withIntermediateDirectories: true)
    }

    @Test func aTreeKeepsItsShapeItsProgramsAndItsInnerLinks() throws {
        let box = try Sandbox()
        let held = try tree(box, rules: Self.tree) { root in
            try nested(root, "a/b")
            try Data("run".utf8).write(to: root.appending(path: "a/b/tool"))
            try #require(chmod(root.appending(path: "a/b/tool").path, 0o4777) == 0)
            try #require(symlink("../b/tool", root.appending(path: "a/b/link").path) == 0)
        }
        var info = stat()
        #expect(lstat(held.appending(path: "a/b/tool").path, &info) == 0 && info.st_mode & 0o7777 == 0o755)
        #expect(
            try FileManager.default.destinationOfSymbolicLink(atPath: held.appending(path: "a/b/link").path)
                == "../b/tool")
    }

    /// The intake writes a link again and never uses it; the held copy is where it is judged.
    @Test(arguments: ["/etc", "../../..", "b/../../x", "../../../x", "link"])
    func aLinkThatLeadsOutIsTakenAsTextAndThenRefused(_ target: String) throws {
        let box = try Sandbox()
        let held = try tree(box, rules: .tree) { root in
            try nested(root, "a/b")
            try #require(symlink(target, root.appending(path: "a/b/link").path) == 0)
        }
        let link = held.appending(path: "a/b/link").path
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link) == target)
        #expect(throws: OutputIntake.replaced) { try StagedTree.check(held, isHeld: true) }
    }

    /// Its date comes along; a flag or an attribute on it does not, and its file is not touched through it.
    @Test func aLinkIsMadeAgainAndNotCopied() throws {
        let box = try Sandbox()
        let old = timespec(tv_sec: 1_000_000_000, tv_nsec: 0)
        let held = try tree(box, rules: .tree) { root in
            try Data("x".utf8).write(to: root.appending(path: "f"))
            let link = root.appending(path: "l").path
            try #require(symlink("f", link) == 0)
            try #require(setxattr(link, "com.example.note", "x", 1, 0, XATTR_NOFOLLOW) == 0)
            try #require(lchflags(link, UInt32(UF_HIDDEN)) == 0)
            try #require(utimensat(AT_FDCWD, link, [old, old], AT_SYMLINK_NOFOLLOW) == 0)
        }
        var info = stat()
        let link = held.appending(path: "l").path
        #expect(lstat(link, &info) == 0 && info.st_mtimespec.tv_sec == old.tv_sec && info.st_flags == 0)
        #expect(getxattr(link, "com.example.note", nil, 0, 0, XATTR_NOFOLLOW) < 0)
        #expect(stat(held.appending(path: "f").path, &info) == 0 && info.st_mtimespec.tv_sec != old.tv_sec)
    }

    @Test func aTreeDeeperOrLargerThanItsRulesIsRefused() throws {
        let box = try Sandbox()
        #expect(throws: OutputIntake.replaced) {
            try tree(box, rules: Self.tree) { try nested($0, "a/b/c/d") }
        }
        #expect(throws: JobError.verificationFailed("The output folder holds too many files.")) {
            try tree(box, rules: Self.tree) { root in
                for index in 0...10 { try Data().write(to: root.appending(path: "\(index)")) }
            }
        }
    }

    @Test func aFolderInAPagesOutputIsRefused() throws {
        let box = try Sandbox()
        #expect(throws: OutputIntake.replaced) { try tree(box, rules: .pages) { try nested($0, "a") } }
    }
}
