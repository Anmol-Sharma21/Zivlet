import Darwin
import Foundation
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import ZivletRuntime

/// An extracted tree publishes whole, or its one top item does, never over anything.
@Suite("An extracted tree is published")
struct TreePublishTests {
    static let replaced = JobError.verificationFailed(StagedFile.replacedMessage)
    static let notAlone = JobError.verificationFailed("The item to publish is not the only one in the output folder.")
    static let quarantine = Data("0081;x;Zivlet;".utf8)
    private let dir: TempDir

    init() throws { dir = try TempDir() }

    private func tree(_ files: [String], item: String? = nil, count: Int? = nil, in box: URL? = nil) throws
        -> StagedOutput
    {
        let box = box ?? dir.url
        let staged = try StagingDirectory.claim(in: box, job: JobID(), ext: "zip")
        let folder = try StagedFolder.make(replacing: staged)
        for path in files {
            let file = folder.path + "/" + path
            let parent = (file as NSString).deletingLastPathComponent
            try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
            try Data("data".utf8).write(to: URL(fileURLWithPath: file))
        }
        let count = try count ?? StagedTree.check(folder).items.count
        return StagedOutput(
            format: .zip, url: folder, byteCount: Int64(4 * files.count), itemCount: count, isTree: true,
            publishedItem: item)
    }

    private func publish(_ output: StagedOutput, as stem: String, ext: String? = nil, in box: URL? = nil) throws
        -> PublishedOutput
    {
        try Publisher().publish(
            output, as: OutputName(stem: stem, ext: ext), in: box ?? dir.url, quarantine: Self.quarantine,
            writerIsGone: false)
    }

    private func listing(_ url: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: url.path).filter { !$0.hasPrefix("._") }.sorted()
    }

    @Test func anExtractedFolderNeverReplacesOneWithTheSameName() throws {
        try dir.file("Photos/mine.txt", "mine")
        let published = try publish(
            tree(["Photos/a.txt", "Photos/sub/b.txt", ".DS_Store"], item: "Photos"), as: "Photos")
        #expect(published.url.lastPathComponent == "Photos 2")
        #expect(published.itemCount == 2)
        #expect(try listing(published.url) == ["a.txt", "sub"])
        #expect(try listing(dir.url) == ["Photos", "Photos 2"], "the staging folder is gone")
        #expect(try listing(dir.url.appending(path: "Photos")) == ["mine.txt"])
    }

    @Test func aCaseTwinIsATakenNameToo() throws {
        try dir.folder("Photos")
        try dir.folder("photos 2")
        #expect(try publish(tree(["Photos/a"], item: "Photos"), as: "Photos").url.lastPathComponent == "Photos 3")
    }

    @Test func theWholeTreeIsPublishedUnderTheGivenName() throws {
        let published = try publish(tree(["a.txt", "sub/b.txt"]), as: "Archive Extracted")
        #expect(try listing(published.url) == ["a.txt", "sub"] && published.itemCount == 2)
        var info = stat()
        #expect(lstat(published.url.path, &info) == 0 && info.st_mode & 0o777 == 0o755)
        #expect(try listing(dir.url) == ["Archive Extracted"])
    }

    @Test(arguments: [("log", String?.none, "log 2"), ("log.txt", "txt", "log 2.txt")])
    func oneTopFileIsPublishedAlone(item: String, ext: String?, expected: String) throws {
        try dir.file(item, "mine")
        let published = try publish(tree([item], item: item), as: "log", ext: ext)
        #expect(published.url.lastPathComponent == expected && !published.url.hasDirectoryPath)
        #expect(published.itemCount == nil && published.byteCount == 4)
        #expect(Publisher.quarantine(of: published.url) == Self.quarantine)
        #expect(try String(contentsOf: dir.url.appending(path: item), encoding: .utf8) == "mine")
        #expect(try listing(dir.url).count == 2)
    }

    @Test(arguments: [String?.none, "D"])
    func everyItemIsQuarantined(item: String?) throws {
        let files = ["D/a", "D/b/c", "D/b/e/f"]
        let published = try publish(tree(files, item: item), as: "Out")
        let base = published.url.path + (item == nil ? "/D" : "")
        for path in ["", "/a", "/b", "/b/c", "/b/e", "/b/e/f"] {
            #expect(Publisher.quarantine(of: URL(fileURLWithPath: base + path)) == Self.quarantine, "\(path)")
        }
        #expect(Publisher.quarantine(of: published.url) == Self.quarantine)
    }

    /// The item names one thing at the top of the tree and nothing else, whatever the worker says.
    @Test(
        arguments: ["../x", "..", ".", "", "D/a", "/etc", "missing", "D/", "d"].map { ("D/a", $0) } + [
            (".hidden", ".hidden"), (".ssh/config", ".ssh"), ("\u{200C}.zshenv", "\u{200C}.zshenv"),
            (".DS_Store", ".DS_Store"),
        ])
    func anUnsafeItemIsRefused(file: String, item: String) throws {
        let output = try tree([file], item: item)
        #expect(throws: Self.notAlone) { try publish(output, as: "x") }
        #expect(try listing(dir.url).count == 1 && access(output.url.path, F_OK) == 0)
    }

    /// Publishing one item must not drop another without a word.
    @Test func anItemWithOthersBesideItIsRefused() throws {
        let output = try tree(["D/a", "other.txt"], item: "D")
        #expect(throws: Self.notAlone) { try publish(output, as: "D") }
    }

    /// The engine asks `ExtractLayout` what to publish, and the publisher must agree with every answer.
    @Test(arguments: [
        ["y.txt", "x/.DS_Store"], ["D/a", ".DS_Store"], ["D/a", "D/.DS_Store"], ["x/.DS_Store"], [".zshenv"],
        ["\u{200C}.zshenv"], ["a", "b"], ["R\u{E9}sum\u{E9}/a"], ["log.txt"],
    ])
    func whatTheLayoutChoosesIsPublished(files: [String]) throws {
        let written = files.map { ArchiveDestination(relativePath: $0, isFolder: false, permissions: 0o644) }
        let item: String? = if case .item(let name) = try ExtractLayout.decide(written: written) { name } else { nil }
        let published = try publish(tree(files, item: item), as: "Out")
        #expect(FileManager.default.fileExists(atPath: published.url.path))
    }

    @Test(arguments: [0, 2, 4])
    func aCountThatIsNotTheTreesIsRefused(count: Int) throws {
        let output = try tree(["D/a", "b"], count: count)
        #expect(throws: JobError.self) { try publish(output, as: "D") }
    }

    @Test(arguments: ["symlink", "fifo", "hard link"])
    func aTreeThatWasTamperedWithIsNotPublished(kind: String) throws {
        let victim = try dir.file("victim.txt", "precious")
        let output = try tree(["D/b/a"], item: "D", count: 4)
        let place = output.url.path + "/D/b/x"
        switch kind {
        case "symlink": #expect(symlink(victim.path, place) == 0)
        case "fifo": #expect(mkfifo(place, 0o600) == 0)
        default: #expect(link(victim.path, place) == 0)
        }
        #expect(throws: Self.replaced) { try publish(output, as: "D") }
        #expect(Publisher.quarantine(of: victim) == nil)
    }

    @Test func aTreeOutsideAStagingFolderIsNeverMoved() throws {
        try dir.file("staged/D/a")
        let output = StagedOutput(
            format: .zip, url: dir.url.appending(path: "staged"), byteCount: 4, itemCount: 2, isTree: true)
        #expect(throws: JobError.invalidDestination) { try publish(output, as: "D") }
    }

    @Test func aTreeThatCannotBeStampedIsRemovedAgain() throws {
        let output = try tree(["D/a", "D/b/c"], item: "D")
        let publisher = Publisher(
            namer: OutputNamer(), registry: .standard, stamp: { _ throws(JobError) in throw .publishFailed(errno: EIO) }
        )
        #expect(throws: JobError.self) {
            try publisher.publish(
                output, as: OutputName(stem: "D", ext: nil), in: dir.url, quarantine: nil, writerIsGone: false)
        }
        #expect(try listing(dir.url) == [])
    }

    @Test func aDiscardedJobLeavesNothing() throws {
        let output = try tree(["D/a/b/c", "x"])
        let workspace = JobWorkspace(
            job: JobID(), stagedFile: output.url.deletingLastPathComponent().appending(path: "staged.zip"))
        try Publisher().discard(workspace)
        #expect(try listing(dir.url) == [])
    }

    @Test func theReaperRemovesADeadJobsTree() throws {
        let output = try tree(["D/a/b/c", "x"])
        let staged = output.url.deletingLastPathComponent().appending(path: "staged.zip")
        #expect(OrphanReaper.removeStaging(staged, volume: VolumeIdentity.of(dir.url)) == .removed)
        #expect(try listing(dir.url) == [])
    }

    /// Undo trashes only what is exactly as published, also when the change is far down.
    @Test(arguments: ["nothing", "looked at", "edited", "added", "removed", "renamed", "folder added"])
    func undoSeesAChangeAtAnyDepth(change: String) throws {
        let published = try publish(tree(["D/a", "D/b/c.txt", "D/b/d.txt"], item: "D"), as: "D")
        let inner = published.url.path + "/b/"
        switch change {
        case "nothing": break
        case "looked at": try Data("view".utf8).write(to: URL(fileURLWithPath: inner + ".DS_Store"))
        case "edited": try Data("mine".utf8).write(to: URL(fileURLWithPath: inner + "c.txt"))
        case "added": try Data("mine".utf8).write(to: URL(fileURLWithPath: inner + "new.txt"))
        case "removed": #expect(unlink(inner + "c.txt") == 0)
        case "renamed": #expect(rename(inner + "c.txt", inner + "e.txt") == 0)
        default: #expect(mkdir(inner + "new", 0o700) == 0)
        }
        let entry = UndoEntry(batch: BatchID(), date: Date(), outputs: [UndoOutput(published)])
        let plan = UndoPlanner.plan(entry, stamp: FileStamp.readOutput)
        if ["nothing", "looked at"].contains(change) {
            #expect(plan == UndoPlan(trash: [published.url], skipped: []))
        } else {
            #expect(plan == UndoPlan(trash: [], skipped: [UndoSkip(url: published.url, reason: .changed)]))
        }
    }

    /// Below a path that is too long for `lstat`, an edit must still be seen, or the folder must not be stamped at all:
    /// Undo would put someone's work in the Trash.
    @Test(arguments: [4, 12])
    func undoNeverMissesAnEditBelowAPathThatIsTooLong(folders: Int) throws {
        let top = try dir.folder("D")
        var open = [Darwin.open(top.path, O_RDONLY | O_DIRECTORY)]
        defer { open.forEach { close($0) } }
        let name = String(repeating: "n", count: 200)
        for _ in 0..<folders {
            let parent = try #require(open.last)
            try #require(mkdirat(parent, name, 0o700) == 0)
            open.append(openat(parent, name, O_RDONLY | O_DIRECTORY))
        }
        let deepest = try #require(open.last)
        let long = String(repeating: "f", count: 250)
        func write(_ text: String) {
            let file = openat(deepest, long, O_CREAT | O_TRUNC | O_WRONLY, 0o600)
            #expect(Darwin.write(file, text, text.utf8.count) == text.utf8.count)
            close(file)
        }
        write("as published")
        let before = FileStamp.readOutput(top)
        write("edited by someone")
        let after = FileStamp.readOutput(top)
        #expect(before == nil || before != after)
        // `TempDir` removes by path, which these are too long for.
        unlinkat(deepest, long, 0)
        for parent in open.dropLast().reversed() { unlinkat(parent, name, AT_REMOVEDIR) }
    }

    @Test func whatWasLeftOutIsPublishedWithTheOutput() throws {
        let skipped = SkippedItems([.link: 2])
        for item in ["D", nil] {
            let made = try tree(["D/a"], item: item)
            let output = StagedOutput(
                format: made.format, url: made.url, byteCount: made.byteCount, itemCount: made.itemCount, isTree: true,
                publishedItem: item, skipped: skipped)
            let published = try publish(output, as: "D")
            #expect(published.skipped == skipped)
            let sent = try JSONDecoder().decode(StagedOutput.self, from: JSONEncoder().encode(output))
            #expect(sent == output)
            #expect(
                try JSONDecoder().decode(PublishedOutput.self, from: JSONEncoder().encode(published)) == published)
        }
    }

    /// It is there, so Undo must not say that it is gone.
    @Test func aFolderThatCannotBeReadIsNeitherChangedNorMissing() throws {
        let published = try publish(tree(["D/a", "D/b/c"], item: "D"), as: "D")
        let inner = published.url.path + "/b"
        #expect(chmod(inner, 0) == 0)
        defer { chmod(inner, 0o700) }
        #expect(FileStamp.readOutput(published.url) == nil)
        let entry = UndoEntry(batch: BatchID(), date: Date(), outputs: [UndoOutput(published)])
        let plan = UndoPlanner.plan(entry, stamp: FileStamp.readForUndo)
        #expect(plan == UndoPlan(trash: [], skipped: [UndoSkip(url: published.url, reason: .unreadable)]))
        try FileManager.default.moveItem(at: published.url, to: dir.url.appending(path: "elsewhere"))
        #expect(UndoPlanner.plan(entry, stamp: FileStamp.readForUndo).skipped.map(\.reason) == [.missing])
        #expect(chmod(dir.url.path + "/elsewhere/b", 0o700) == 0)
    }

    /// FAT and exFAT keep the quarantine in `._` files, which are not items; HFS+ has its own naming rules.
    @Test(arguments: DiskImage.FileSystem.allCases)
    func itWorksOnOtherVolumes(fileSystem: DiskImage.FileSystem) throws {
        let ran: Void? = try DiskImage.with(fileSystem) { volume in
            try FileManager.default.createDirectory(
                at: volume.appending(path: "Photos"), withIntermediateDirectories: false)
            let output = try tree(["Photos/a.txt", "Photos/sub/b.txt"], item: "Photos", in: volume)
            let published = try publish(output, as: "Photos", in: volume)
            #expect(published.url.lastPathComponent == "Photos 2" && published.itemCount == 2)
            for path in ["", "/a.txt", "/sub", "/sub/b.txt"] {
                let item = URL(fileURLWithPath: published.url.path + path)
                #expect(Publisher.quarantine(of: item) == Self.quarantine, "\(path)")
            }
            #expect(FileStamp.readOutput(published.url) == UndoOutput(published).stamp)
            let dropped = try tree(["a.txt", "sub/b.txt", "sub/deep/c.txt"], in: volume)
            for path in ["", "/a.txt", "/sub", "/sub/b.txt", "/sub/deep", "/sub/deep/c.txt"] {
                #expect(setxattr(dropped.url.path + path, Publisher.quarantineName, "0081;", 5, 0, 0) == 0)
            }
            try StagingDirectory.remove(dropped.url.deletingLastPathComponent().appending(path: "staged.zip"))
            #expect(try listing(volume).filter { $0.hasPrefix(".zivlet") } == [])
        }
        if ran == nil { try Test.cancel("No \(fileSystem.rawValue) disk image can be made here.") }
    }

    /// HFS+, FAT and exFAT give names back decomposed: the same name in other bytes than the engine reported.
    @Test(
        arguments: DiskImage.FileSystem.allCases,
        ["R\u{E9}sum\u{E9}", "\u{D55C}\u{AE00}", "\u{1F469}\u{200D}\u{1F52C} \u{1F4C1}"])
    func aNameTheVolumeSpellsItsOwnWayIsPublished(fileSystem: DiskImage.FileSystem, name: String) throws {
        let ran: Void? = try DiskImage.with(fileSystem) { volume in
            let output = try tree(["\(name)/\(name).txt", "\(name)/b"], item: name, in: volume)
            let published = try publish(output, as: name, in: volume)
            #expect(published.url.lastPathComponent == name && published.itemCount == 2)
            #expect(FileStamp.readOutput(published.url) == UndoOutput(published).stamp)
            let entry = UndoEntry(batch: BatchID(), date: Date(), outputs: [UndoOutput(published)])
            #expect(UndoPlanner.plan(entry, stamp: FileStamp.readOutput).trash == [published.url])
            let file = try publish(
                tree(["\(name).txt"], item: "\(name).txt", in: volume), as: name, ext: "txt", in: volume)
            #expect(file.url.lastPathComponent == name + ".txt" && file.itemCount == nil)
        }
        if ran == nil { try Test.cancel("No \(fileSystem.rawValue) disk image can be made here.") }
    }

    @Test func aNameWithAColonIsPublished() throws {
        let published = try publish(tree(["a:b/c:d"], item: "a:b"), as: "out")
        #expect(published.url.lastPathComponent == "out")
        #expect(try listing(published.url) == ["c:d"])
    }

    /// The counter goes before the extension, which keeps its case.
    @Test(arguments: [
        ("Photo.JPG", "Photo 2.JPG"), ("a.Tar", "a 2.Tar"), ("log", "log 2"), ("a.b c", "a.b c 2"),
        ("x.pdf", "x 2.pdf"),
    ])
    func aTakenNameGetsItsNumberBeforeTheExtension(item: String, expected: String) throws {
        let input = try dir.file("in/photos.zip")
        try dir.file(item, "mine")
        let job = JobID()
        let request = try JobRequest(
            id: job, input: InputItem(url: input, format: .zip, byteCount: 4), operation: .extract(ExtractSpec()),
            destination: dir.url)
        let folder = try StagedFolder.make(replacing: StagingDirectory.claim(in: dir.url, job: job, ext: "zip"))
        try Data("data".utf8).write(to: folder.appending(path: item))
        let output = StagedOutput(
            format: .zip, url: folder, byteCount: 4, itemCount: 1, isTree: true, publishedItem: item)
        #expect(try Publisher().publish(output, for: request).url.lastPathComponent == expected)
    }

    /// `errno` belongs to whatever failed last, which is not always what stopped the reading.
    @Test func anOutputThatCannotBeStampedSaysWhy() throws {
        let image = dir.url.appending(path: "image.dmg")
        let output = try tree(["D/a", "D/b/c"], item: "D")
        let mount = dir.url.appending(path: "D/b")
        defer { DiskImage.detach(mount) }
        let publisher = Publisher(
            namer: OutputNamer(), registry: .standard,
            stamp: { (url) throws(JobError) in
                _ = DiskImage.attach(.hfsPlus, image: image, mount: mount)
                errno = 0
                return try FileStamp.readPublished(url)
            })
        #expect(throws: Self.replaced) {
            try publisher.publish(
                output, as: OutputName(stem: "D", ext: nil), in: dir.url, quarantine: nil, writerIsGone: false)
        }
    }
}
