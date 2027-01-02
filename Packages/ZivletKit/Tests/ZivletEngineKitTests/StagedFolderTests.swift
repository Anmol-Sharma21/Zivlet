import Darwin
import EngineTestSupport
import Foundation
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

/// A claimed staging folder as the runtime makes one: `.zivlet-<job>` (0700) holding an empty `staged.jpg`.
private struct Claimed {
    let dir: URL
    let workspace: JobWorkspace

    init() throws {
        let job = JobID()
        dir = FileManager.default.temporaryDirectory.appending(
            path: "zivlet-folder-\(UUID().uuidString)", directoryHint: .isDirectory)
        let staging = dir.appending(path: "\(JobWorkspace.stagingFolderPrefix)\(job)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(
            at: staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let staged = staging.appending(path: "staged.jpg", directoryHint: .notDirectory)
        try Data().write(to: staged)
        workspace = JobWorkspace(job: job, stagedFile: staged)
    }

    func remove() { try? FileManager.default.removeItem(at: dir) }

    func add(_ name: String, _ text: String, to folder: URL) throws {
        let handle = try StagedFolder.createItem(named: name, in: folder)
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
    }
}

@Suite("A staged folder: made, filled, checked and removed")
struct StagedFolderTests {
    private static let replaced = JobError.verificationFailed(StagedFile.replacedMessage)

    @Test func theFolderReplacesTheClaimedFileAndIsPrivate() throws {
        let claimed = try Claimed()
        defer { claimed.remove() }

        let folder = try StagedFolder.make(for: claimed.workspace)

        #expect(folder.path == claimed.workspace.stagedFolder.path && folder.lastPathComponent == "staged")
        #expect(!FileManager.default.fileExists(atPath: claimed.workspace.stagedFile.path))
        var info = stat()
        try #require(lstat(folder.path, &info) == 0)
        #expect(info.st_mode & S_IFMT == S_IFDIR && info.st_mode & 0o777 == 0o700)
    }

    @Test func anythingAlreadyAtTheFoldersPlaceIsRefused() throws {
        let claimed = try Claimed()
        defer { claimed.remove() }
        try FileManager.default.createSymbolicLink(
            at: claimed.workspace.stagedFolder, withDestinationURL: claimed.dir)

        #expect(throws: Self.replaced) { try StagedFolder.make(for: claimed.workspace) }
    }

    @Test func itemsAreCountedAndMeasured() throws {
        let claimed = try Claimed()
        defer { claimed.remove() }
        let folder = try StagedFolder.make(for: claimed.workspace)
        try claimed.add("Page 001.jpg", "one", to: folder)
        try claimed.add("Page 002.jpg", "three", to: folder)

        let contents = try StagedFolder.check(folder)

        #expect(contents.names == ["Page 001.jpg", "Page 002.jpg"] && contents.byteCount == 8)
    }

    private static let pages = ["._Page 001.jpg", "._Page 009.jpg", "Page 001.jpg"]

    /// What a staged folder with `pages` in it holds, as the flat check and the tree check see it.
    private func checked(in box: URL) throws -> [[String]] {
        let staging = box.appending(path: ".zivlet-pages")
        #expect(mkdir(staging.path, 0o700) == 0)
        let folder = try StagedFolder.make(replacing: staging.appending(path: "staged.jpg"))
        for name in Self.pages { try Data("x".utf8).write(to: folder.appending(path: name)) }
        return [try StagedFolder.check(folder).names, try StagedTree.check(folder).items.map(\.path)]
    }

    /// FAT keeps an item's extended attributes in a file beside it; only one that belongs to an item is not an item.
    @Test(arguments: DiskImage.FileSystem.allCases)
    func anAttributesFileBesideItsItemIsNoItemWhereTheVolumeHasNoAttributes(fileSystem: DiskImage.FileSystem) throws {
        let keepsAttributes = [.hfsPlus, .caseSensitiveAPFS].contains(fileSystem)
        let expected = keepsAttributes ? Self.pages : Array(Self.pages.dropFirst())
        let found = try DiskImage.with(fileSystem) { volume in try checked(in: volume) }
        guard let found else { try Test.cancel("No \(fileSystem.rawValue) disk image can be made here.") }
        #expect(found == [expected, expected])
    }

    /// APFS keeps attributes itself, so there nothing but the job could have written such a file.
    @Test func anAttributesFileIsAnItemOnTheMacsOwnDisk() throws {
        let dir = try TempDir()
        #expect(try checked(in: dir.url) == [Self.pages, Self.pages])
    }

    @Test func anItemIsNeverWrittenTwice() throws {
        let claimed = try Claimed()
        defer { claimed.remove() }
        let folder = try StagedFolder.make(for: claimed.workspace)
        try claimed.add("Page 001.jpg", "one", to: folder)

        #expect(throws: Self.replaced) { try StagedFolder.createItem(named: "Page 001.jpg", in: folder) }
    }

    @Test(arguments: ["", ".", "..", "a/b.jpg", "../b.jpg", "a:b.jpg", "a\u{0}b.jpg", "a\nb.jpg"])
    func anItemNameIsOneSafeComponent(name: String) throws {
        let claimed = try Claimed()
        defer { claimed.remove() }
        let folder = try StagedFolder.make(for: claimed.workspace)

        #expect(throws: JobError.self) { try StagedFolder.createItem(named: name, in: folder) }
        #expect(try StagedFolder.check(folder).names.isEmpty)
    }

    @Test(arguments: ["symlink", "folder", "hard link"])
    func onlyPlainFilesWithOneLinkPass(kind: String) throws {
        let claimed = try Claimed()
        defer { claimed.remove() }
        let folder = try StagedFolder.make(for: claimed.workspace)
        let victim = claimed.dir.appending(path: "victim.txt")
        try Data("precious".utf8).write(to: victim)
        let item = folder.appending(path: "Page 001.jpg")
        switch kind {
        case "symlink": try FileManager.default.createSymbolicLink(at: item, withDestinationURL: victim)
        case "folder": try FileManager.default.createDirectory(at: item, withIntermediateDirectories: false)
        default: try FileManager.default.linkItem(at: victim, to: item)
        }

        #expect(throws: Self.replaced) { try StagedFolder.check(folder) }
    }

    @Test func aFolderOpenToOthersOrSwappedForALinkIsRefused() throws {
        let claimed = try Claimed()
        defer { claimed.remove() }
        let folder = try StagedFolder.make(for: claimed.workspace)
        try #require(chmod(folder.path, 0o755) == 0)
        #expect(throws: Self.replaced) { try StagedFolder.check(folder) }

        try #require(rmdir(folder.path) == 0)
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: claimed.dir)
        #expect(throws: Self.replaced) { try StagedFolder.check(folder) }
    }

    @Test func moreItemsThanTheLimitAreRefused() throws {
        let claimed = try Claimed()
        defer { claimed.remove() }
        let folder = try StagedFolder.make(for: claimed.workspace)
        for index in 1...3 { try claimed.add("Page 00\(index).jpg", "x", to: folder) }

        #expect(try StagedFolder.check(folder, limit: 3).names.count == 3)
        #expect(throws: JobError.self) { try StagedFolder.check(folder, limit: 2) }
        #expect(PDFLimits.maxFolderItems == 10_000)
    }

    /// The job's own folder swapped for a link: nothing is made, read or written behind it.
    @Test func aSwappedStagingFolderIsNotFollowed() throws {
        let claimed = try Claimed()
        defer { claimed.remove() }
        let files = FileManager.default
        let folder = try StagedFolder.make(for: claimed.workspace)
        let staging = folder.deletingLastPathComponent()
        let moved = claimed.dir.appending(path: "moved", directoryHint: .isDirectory)
        try files.moveItem(at: staging, to: moved)
        try files.createSymbolicLink(
            at: claimed.dir.appending(path: staging.lastPathComponent, directoryHint: .notDirectory),
            withDestinationURL: moved)
        let replaced = JobError.verificationFailed(StagedFile.replacedMessage)

        #expect(throws: replaced) { try StagedFolder.createItem(named: "a.jpg", in: folder) }
        #expect(throws: replaced) { try StagedFolder.check(folder) }
        try files.removeItem(at: moved.appending(path: "staged"))
        #expect(throws: replaced) { try StagedFolder.make(for: claimed.workspace) }
        #expect(try files.contentsOfDirectory(atPath: moved.path).isEmpty)
    }

    /// Links are removed as links: what they point to stays.
    @Test func removingTakesTheItemsAndLinksButFollowsNothing() throws {
        let claimed = try Claimed()
        defer { claimed.remove() }
        let folder = try StagedFolder.make(for: claimed.workspace)
        let victims = claimed.dir.appending(path: "victims", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: victims, withIntermediateDirectories: false)
        try Data("precious".utf8).write(to: victims.appending(path: "a.txt"))
        try claimed.add("Page 001.jpg", "one", to: folder)
        try FileManager.default.createSymbolicLink(
            at: folder.appending(path: "Page 002.jpg"), withDestinationURL: victims)

        try StagedFolder.remove(folder)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(throws: Never.self) { try StagedFolder.remove(folder) }

        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: victims)
        try StagedFolder.remove(folder)
        #expect(FileManager.default.fileExists(atPath: victims.appending(path: "a.txt").path))
    }

    @Test func aStagedOutputWithoutAnItemCountIsAFile() throws {
        let url = URL(fileURLWithPath: "/tmp/.zivlet-x/staged")
        let folder = StagedOutput(format: .jpg, url: url, byteCount: 8, itemCount: 2)
        #expect(try JSONDecoder().decode(StagedOutput.self, from: JSONEncoder().encode(folder)) == folder)

        let old = Data(#"{"format":"jpg","url":"file:///tmp/a.jpg","byteCount":8}"#.utf8)
        #expect(try JSONDecoder().decode(StagedOutput.self, from: old).itemCount == nil)
    }
}
