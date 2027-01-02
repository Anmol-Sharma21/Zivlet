import Darwin
import Foundation
import TestSupport
import Testing
import ZivletCore

@testable import ZivletEngineKit

/// A staged folder with folders in it: what an extraction writes.
@Suite("The staged tree")
struct StagedTreeTests {
    static let replaced = JobError.verificationFailed(StagedFile.replacedMessage)
    private let dir: TempDir
    private let folder: URL

    init() throws {
        dir = try TempDir()
        folder = try StagedFolder.make(replacing: try dir.file(".zivlet-a/staged.zip", ""))
        chmod(folder.deletingLastPathComponent().path, 0o700)
    }

    private func file(_ path: String, _ text: String = "data") throws { try dir.file(".zivlet-a/staged/" + path, text) }

    private func path(_ name: String) -> String { folder.path + "/" + name }

    @Test func filesAndFoldersAreCountedAndMeasured() throws {
        try file("Photos/a.txt", "12345")
        try file("Photos/sub/b.txt", "123")
        try file("top.txt", "1")
        #expect(mkdir(path("empty"), 0o700) == 0)
        let contents = try StagedTree.check(folder)
        #expect(
            contents.items == [
                .init(path: "Photos", isFolder: true), .init(path: "Photos/a.txt", isFolder: false),
                .init(path: "Photos/sub", isFolder: true), .init(path: "Photos/sub/b.txt", isFolder: false),
                .init(path: "empty", isFolder: true), .init(path: "top.txt", isFolder: false),
            ])
        #expect(contents.byteCount == 9)
    }

    /// The extractor only ever makes plain files, folders and links between them, so anything else at any depth was put there by another.
    @Test(arguments: ["symlink", "folder symlink", "fifo", "hard link"], ["", "sub/", "sub/deep/"])
    func anythingElseIsRefused(kind: String, place: String) throws {
        try file("sub/deep/a.txt")
        let victim = try dir.file("victim/secret.txt", "precious")
        let target = path(place + "x")
        switch kind {
        case "symlink": #expect(symlink(victim.path, target) == 0)
        case "folder symlink": #expect(symlink(victim.deletingLastPathComponent().path, target) == 0)
        case "fifo": #expect(mkfifo(target, 0o600) == 0)
        default: #expect(link(victim.path, target) == 0)
        }
        #expect(throws: Self.replaced) { try StagedTree.check(folder) }
    }

    @Test func linksInsideAreItemsAndAreNotFollowed() throws {
        try file("T/a.txt")
        try file("T/d/b.txt")
        #expect(symlink("d/b.txt", path("T/l")) == 0 && symlink("../d", path("T/d/up")) == 0)
        let contents = try StagedTree.check(folder, publishing: "T")
        #expect(Set(contents.items.map(\.path)) == ["T", "T/a.txt", "T/d", "T/d/b.txt", "T/l", "T/d/up"])
        #expect(contents.items.filter(\.isFolder).map(\.path).sorted() == ["T", "T/d"])
        #expect(try contents.byteCount == Int64(Data(contentsOf: URL(filePath: path("T/a.txt"))).count * 2))
    }

    @Test(arguments: ["/etc", "../..", "../../staged/T", "gone", "l", "../T/a.txt", "..", "d/../.."])
    func aLinkOutOfTheItemThatIsPublishedIsRefused(target: String) throws {
        try file("T/a.txt")
        try file("T/d/b.txt")
        #expect(symlink(target, path("T/l")) == 0)
        #expect(throws: Self.replaced) { try StagedTree.check(folder, publishing: "T") }
    }

    @Test func aLinkThatIsItselfPublishedIsRefused() throws {
        try file(".DS_Store")
        #expect(symlink(".DS_Store", path("l")) == 0)
        #expect(throws: Self.replaced) { try StagedTree.check(folder, publishing: "l") }
    }

    @Test func theLimitCountsFilesAndFolders() throws {
        try file("a/b/c.txt")
        #expect(try StagedTree.check(folder, limit: 3).items.count == 3)
        #expect(throws: JobError.unsupportedInput(.tooManyEntries)) { try StagedTree.check(folder, limit: 2) }
    }

    @Test func aTreeOpenToOthersOrSwappedForALinkIsRefused() throws {
        chmod(folder.path, 0o755)
        #expect(throws: Self.replaced) { try StagedTree.check(folder) }
        #expect(rmdir(folder.path) == 0)
        let other = try dir.folder("other")
        chmod(other.path, 0o700)
        #expect(symlink(other.path, folder.path) == 0)
        #expect(throws: Self.replaced) { try StagedTree.check(folder) }
    }

    /// A failed job leaves nothing behind, and what a planted link points to is not Zivlet's to delete.
    @Test func removingTakesTheWholeTreeAndFollowsNoLink() throws {
        try file("a/b/c/d.txt")
        try file("a/e.txt")
        let sentinel = try dir.file("victim/sentinel.txt", "precious")
        let victim = sentinel.deletingLastPathComponent().path
        #expect(symlink(victim, path("a/b/link")) == 0 && symlink(sentinel.path, path("a/file")) == 0)
        #expect(mkfifo(path("a/b/pipe"), 0o600) == 0)
        let staging = open(folder.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY)
        defer { close(staging) }
        try StagedFolder.remove(named: "staged", in: staging)
        #expect(access(folder.path, F_OK) != 0)
        #expect(try String(contentsOf: sentinel, encoding: .utf8) == "precious")
        #expect(throws: Never.self) { try StagedFolder.remove(named: "staged", in: staging) }
    }

    @Test func onlyTheListedItemsAreRemoved() throws {
        try file("a/b/mine.txt")
        try file("c/mine.txt")
        let contents = try StagedTree.check(folder)
        try file("a/b/theirs.txt")
        try StagedTree.remove(folder, only: contents)
        #expect(access(path("a/b/theirs.txt"), F_OK) == 0)
        #expect(access(path("a/b/mine.txt"), F_OK) != 0 && access(path("c"), F_OK) != 0)
    }

    @Test func aTreeDeeperThanTheOpenFileLimitIsFine() throws {
        let deep = Array(repeating: "d", count: 400).joined(separator: "/")
        try file(deep + "/a.txt")
        #expect(try StagedTree.check(folder).items.count == 401)
        let staging = open(folder.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY)
        defer { close(staging) }
        try StagedFolder.remove(named: "staged", in: staging)
        #expect(access(folder.path, F_OK) != 0)
    }

    @Test func aStagedOutputFromBeforeTreesStillDecodes() throws {
        let url = URL(fileURLWithPath: "/tmp/.zivlet-x/staged")
        let tree = StagedOutput(
            format: .zip, url: url, byteCount: 8, itemCount: 2, isTree: true, publishedItem: "Photos")
        #expect(try JSONDecoder().decode(StagedOutput.self, from: JSONEncoder().encode(tree)) == tree)
        let old = Data(#"{"format":"jpg","url":"file:///tmp/a","byteCount":8,"itemCount":3}"#.utf8)
        let decoded = try JSONDecoder().decode(StagedOutput.self, from: old)
        #expect(!decoded.isTree && decoded.publishedItem == nil && decoded.itemCount == 3 && decoded.skipped == nil)
    }

    /// A volume mounted inside the tree is not the job's: it is neither published nor emptied.
    @Test func anotherVolumeInTheTreeIsNeverEntered() throws {
        try file("a.txt")
        #expect(mkdir(path("sub"), 0o700) == 0)
        let image = dir.url.appending(path: "image.dmg")
        defer { DiskImage.detach(URL(fileURLWithPath: path("sub"))) }
        guard DiskImage.attach(.hfsPlus, image: image, mount: URL(fileURLWithPath: path("sub"))) else {
            try Test.cancel("No disk image can be made here.")
        }
        try Data("precious".utf8).write(to: URL(fileURLWithPath: path("sub/mine.txt")))
        #expect(throws: Self.replaced) { try StagedTree.check(folder) }
        let staging = open(folder.deletingLastPathComponent().path, O_RDONLY)
        defer { close(staging) }
        #expect(throws: Self.replaced) { try StagedFolder.remove(named: "staged", in: staging) }
        #expect(access(path("sub/mine.txt"), F_OK) == 0)
    }

    /// Mounted on the folder itself, where the walk starts.
    @Test func aVolumeMountedOnTheTreeIsNeitherCheckedNorEmptied() throws {
        let mount = folder
        defer { DiskImage.detach(mount) }
        guard DiskImage.attach(.hfsPlus, image: dir.url.appending(path: "image.dmg"), mount: mount) else {
            try Test.cancel("No disk image can be made here.")
        }
        chmod(mount.path, 0o700)
        try file("mine.txt", "precious")
        #expect(throws: Self.replaced) { try StagedTree.check(folder) }
        #expect(throws: Self.replaced) { try StagedFolder.check(folder) }
        #expect(throws: Self.replaced) { try StagedTree.visit(folder) { _, _, _ in } }
        let staging = open(folder.deletingLastPathComponent().path, O_RDONLY)
        defer { close(staging) }
        #expect(throws: Self.replaced) { try StagedFolder.remove(named: "staged", in: staging) }
        let listed = StagedTree.Contents(items: [.init(path: "mine.txt", isFolder: false)], byteCount: 8)
        #expect(throws: Self.replaced) { try StagedTree.remove(folder, only: listed) }
        #expect(throws: Self.replaced) { try StagedFolder.remove(folder, only: ["mine.txt"]) }
        #expect(access(path("mine.txt"), F_OK) == 0)
    }

    /// Taking a published tree back leaves what someone mounted in it, even under a name the tree had.
    @Test func takingATreeBackDeletesNothingOnAnotherVolume() throws {
        try file("sub/mine.txt")
        try file("a.txt")
        let listed = try StagedTree.check(folder)
        let mount = URL(fileURLWithPath: path("sub"))
        defer { DiskImage.detach(mount) }
        guard DiskImage.attach(.hfsPlus, image: dir.url.appending(path: "image.dmg"), mount: mount) else {
            try Test.cancel("No disk image can be made here.")
        }
        try file("sub/mine.txt", "precious")
        try StagedTree.remove(folder, only: listed)
        #expect(access(path("sub/mine.txt"), F_OK) == 0 && access(path("a.txt"), F_OK) != 0)
    }

    /// macOS keeps attributes in files only, so a folder of that name is somebody's.
    @Test func aFolderNamedLikeACompanionIsAnItem() throws {
        let found: [String]? = try DiskImage.with(.exFAT) { volume in
            let staging = volume.appending(path: ".zivlet-x")
            #expect(mkdir(staging.path, 0o700) == 0)
            let tree = try StagedFolder.make(replacing: staging.appending(path: "staged.zip"))
            #expect(mkdir(tree.path + "/._a", 0o700) == 0)
            try Data("x".utf8).write(to: tree.appending(path: "a"))
            return try StagedTree.check(tree).items.map(\.path)
        }
        guard let found else { try Test.cancel("No disk image can be made here.") }
        #expect(found == ["._a", "a"])
    }

    /// An entry that was listed but is not found may only be one whose name cannot be spelled: it must not go unseen.
    @Test func anEntryThatIsListedButNotFoundIsNotLeftOut() throws {
        for name in ["a", "b", "c"] { try file(name) }
        let all = ["a", "b", "c"]
        #expect(throws: JobError.publishFailed(errno: ENOENT)) {
            try StagedTree.visit(folder) { _, name, _ in
                for other in all where other != name { Darwin.unlink(path(other)) }
            }
        }
    }
}
