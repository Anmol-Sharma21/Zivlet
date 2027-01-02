import Darwin
import EngineTestSupport
import Foundation
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import ZivletRuntime

/// Jobs that write a folder: one exclusive rename of the whole folder, never over anything, and nothing
/// left behind by a failure or a cancel.
@Suite("A job publishes a folder of outputs")
struct FolderPublishTests {
    static let pages = ["Page 001.jpg", "Page 002.jpg", "Page 003.jpg"]
    static let replaced = JobError.verificationFailed(StagedFile.replacedMessage)
    let publisher = Publisher()

    private func staged(
        _ request: JobRequest, publisher: Publisher? = nil, names: [String] = pages
    ) throws -> StagedOutput {
        let workspace = try (publisher ?? self.publisher).claimStaging(for: request)
        let folder = try StagedFolder.make(for: workspace)
        for name in names { try ScriptedEngine.write("page", named: name, in: folder) }
        return StagedOutput(
            format: request.target, url: folder, byteCount: Int64(4 * names.count), itemCount: names.count)
    }

    private func items(_ folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    private func scheduler(_ engine: ScriptedEngine) -> JobScheduler {
        JobScheduler(
            engines: [engine], lanes: .standard(performanceCores: 4), records: nil, processes: SystemProcesses(),
            clock: { .zero })
    }

    @Test func aFolderIsPublishedUnderThePagesNameWithItsItemsAndQuarantine() throws {
        let box = try Sandbox()
        let value = Data("0083;65f0a1b2;Safari;".utf8)
        let request = try box.request("Report.png", .png, to: .jpg, quarantine: value)

        let published = try publisher.publish(try staged(request), for: request)

        #expect(box.listing == ["Report JPG Pages"])
        #expect(published.url.lastPathComponent == "Report JPG Pages")
        #expect(published.itemCount == 3 && published.byteCount == 12 && published.format == .jpg)
        #expect(try items(published.url) == Self.pages)
        #expect(Publisher.quarantine(of: published.url) == value)
        for name in Self.pages { #expect(Publisher.quarantine(of: published.url.appending(path: name)) == value) }
    }

    @Test func aTakenNameGetsTheCounterAndIsLeftAlone() throws {
        let box = try Sandbox()
        let first = try box.request("Report.png", .png, to: .jpg)
        let mine = try publisher.publish(try staged(first), for: first)
        let second = try box.request("Report.png", .png, to: .jpg)

        let published = try publisher.publish(try staged(second, names: ["Page 001.jpg"]), for: second)

        #expect(published.url.lastPathComponent == "Report JPG Pages 2" && published.itemCount == 1)
        #expect(try items(mine.url) == Self.pages)
    }

    /// A plain rename would put a folder over an empty one; the exclusive rename must not.
    @Test func anExistingEmptyFolderOrFileIsNeverReplaced() throws {
        let box = try Sandbox()
        let theirs = box.dir.appending(path: "Report JPG Pages", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: theirs, withIntermediateDirectories: false)
        try box.file("Report JPG Pages 2", "theirs")
        let request = try box.request("Report.png", .png, to: .jpg)

        let published = try publisher.publish(try staged(request), for: request)

        #expect(published.url.lastPathComponent == "Report JPG Pages 3")
        #expect(try items(theirs).isEmpty)
        #expect(try String(contentsOf: box.dir.appending(path: "Report JPG Pages 2"), encoding: .utf8) == "theirs")
    }

    /// Like a converted file's: readable by whoever may read the destination, not closed like the staging folder.
    @Test func thePublishedFolderHasAnOrdinaryFoldersPermissions() throws {
        let box = try Sandbox()
        let request = try box.request("Report.png", .png, to: .jpg)
        let published = try publisher.publish(try staged(request), for: request)
        var info = stat()
        try #require(lstat(published.url.path, &info) == 0)
        #expect(info.st_mode & 0o777 == 0o755)
    }

    @Test(arguments: ["symlink", "folder", "hard link", "swapped folder"])
    func aFolderThatWasTamperedWithIsNotPublished(kind: String) throws {
        let box = try Sandbox()
        let victim = try box.file("victim.txt", "precious")
        let request = try box.request("Report.png", .png, to: .jpg)
        let output = try staged(request)
        let item = output.url.appending(path: Self.pages[1])
        try FileManager.default.removeItem(at: kind == "swapped folder" ? output.url : item)
        switch kind {
        case "symlink": try FileManager.default.createSymbolicLink(at: item, withDestinationURL: victim)
        case "folder": try FileManager.default.createDirectory(at: item, withIntermediateDirectories: false)
        case "hard link": try FileManager.default.linkItem(at: victim, to: item)
        default: try FileManager.default.createSymbolicLink(at: output.url, withDestinationURL: box.dir)
        }

        #expect(throws: Self.replaced) { try publisher.publish(output, for: request) }

        #expect(box.listing == [".zivlet-\(request.id)", "victim.txt"])
        #expect(try String(contentsOf: victim, encoding: .utf8) == "precious")
    }

    @Test func aFolderWithFewerOrMoreItemsThanReportedIsNotPublished() throws {
        let box = try Sandbox()
        let request = try box.request("Report.png", .png, to: .jpg)
        let output = try staged(request)
        for count in [0, 2, 4] {
            let wrong = StagedOutput(format: .jpg, url: output.url, byteCount: 12, itemCount: count)
            #expect(throws: JobError.self, "\(count)") { try publisher.publish(wrong, for: request) }
        }
        #expect(box.listing == [".zivlet-\(request.id)"])
    }

    /// The worker names the staged folder; one outside this job's own staging folder is never moved.
    @Test func aFolderOutsideTheJobsStagingIsNeverMoved() throws {
        let box = try Sandbox()
        let request = try box.request("Report.png", .png, to: .jpg)
        let other = try box.request("Other.png", .png, to: .jpg)
        let foreign = try staged(other)
        #expect(throws: JobError.invalidDestination) { try publisher.publish(foreign, for: request) }
        #expect(try items(foreign.url) == Self.pages)
    }

    @Test func aFolderThatCannotBeStampedIsRemovedAgain() throws {
        let box = try Sandbox()
        let request = try box.request("Report.png", .png, to: .jpg)
        let blind = Publisher(namer: OutputNamer(), registry: .standard) { _ throws(JobError) in
            throw .publishFailed(errno: EIO)
        }
        #expect(throws: JobError.publishFailed(errno: EIO)) {
            try blind.publish(try staged(request, publisher: blind), for: request)
        }
        #expect(box.listing.isEmpty)
    }

    @Test func aJobPublishesItsFolderThroughTheScheduler() async throws {
        let box = try Sandbox()
        try box.media("Report.png")
        let scheduler = scheduler(ScriptedEngine(execution: .items(Self.pages)))
        let request = try box.request("Report.png", .png, to: .jpg)
        let batch = await scheduler.submit([request])
        let events = await scheduler.collect(until: batch)
        let output = try #require(events.states(of: request.id).last?.published)
        #expect(output.itemCount == 3 && box.listing == ["Report JPG Pages", "Report.png"])
    }

    @Test func aFailureAfterItemsWereWrittenLeavesNothing() async throws {
        let box = try Sandbox()
        let scheduler = scheduler(ScriptedEngine(execution: .items(Self.pages, then: .fail(.diskFull))))
        let request = try box.request("Report.png", .png, to: .jpg)
        let batch = await scheduler.submit([request])
        let events = await scheduler.collect(until: batch)
        #expect(events.states(of: request.id).last == .failed(.diskFull))
        await scheduler.waitUntilIdle()
        #expect(box.listing.isEmpty)
    }

    @Test func aCancelAfterItemsWereWrittenLeavesNothing() async throws {
        let box = try Sandbox()
        let engine = ScriptedEngine(execution: .items(Self.pages, then: .waitUntilCancelled))
        let scheduler = scheduler(engine)
        let request = try box.request("Report.png", .png, to: .jpg)
        let batch = await scheduler.submit([request])
        await engine.reachedExecute.wait()
        await scheduler.cancel(batch: batch)
        let events = await scheduler.collect(until: batch)
        #expect(events.states(of: request.id).last == .cancelled)
        await scheduler.waitUntilIdle()
        #expect(box.listing.isEmpty)
    }

    @Test func theReaperRemovesADeadJobsStagedFolder() throws {
        let box = try Sandbox()
        let store = JobRecordStore(directory: box.dir.appending(path: "records"))
        let request = try box.request("Report.png", .png, to: .jpg)
        let workspace = try publisher.claimStaging(for: request)
        let folder = try StagedFolder.make(for: workspace)
        for name in Self.pages { try ScriptedEngine.write("page", named: name, in: folder) }
        try store.write(JobRecord(job: request.id, ownerPID: 100, stagedFile: workspace.stagedFile))

        let report = OrphanReaper(store: store, processes: FakeProcesses(), currentPID: 1).reap()

        #expect(report.removedFiles == 1 && !box.listing.contains(".zivlet-\(request.id)"))
    }

    /// The staging folder itself swapped for a link: the link goes, and nothing behind it is touched.
    @Test(arguments: ["discard", "reap"])
    func cleaningUpNeverFollowsASwappedStagingFolder(how: String) throws {
        let box = try Sandbox()
        let files = FileManager.default
        let request = try box.request("Report.png", .png, to: .jpg)
        let workspace = try publisher.claimStaging(for: request)
        let staging = workspace.stagedFile.deletingLastPathComponent()
        let victim = box.dir.appending(path: "victim", directoryHint: .isDirectory)
        let pages = victim.appending(path: "staged", directoryHint: .isDirectory)
        try files.createDirectory(at: pages, withIntermediateDirectories: true)
        for file in [
            pages.appending(path: "keep.jpg"), victim.appending(path: "staged.jpg"),
            victim.appending(path: ".staged.jpg-keep"),
        ] { try Data("precious".utf8).write(to: file) }
        try files.moveItem(at: staging, to: box.dir.appending(path: "moved"))
        try files.createSymbolicLink(
            at: box.dir.appending(path: staging.lastPathComponent, directoryHint: .notDirectory),
            withDestinationURL: victim)

        if how == "discard" {
            try publisher.discard(workspace)
        } else {
            #expect(OrphanReaper.removeStaging(workspace.stagedFile, volume: nil) == .removed)
        }
        #expect(!box.listing.contains(staging.lastPathComponent))

        #expect(try items(victim) == [".staged.jpg-keep", "staged", "staged.jpg"])
        #expect(try items(pages) == ["keep.jpg"])
    }

    @Test func aPublishedOutputWithoutAnItemCountIsAFile() throws {
        let file = PublishedOutput(
            url: URL(fileURLWithPath: "/x/a.png"), format: .png, byteCount: 3, fileID: 1,
            modified: Date(timeIntervalSince1970: 1_800_000_000))
        let encoded = try JSONEncoder().encode(file)
        #expect(!String(decoding: encoded, as: UTF8.self).contains("itemCount"))
        #expect(try JSONDecoder().decode(PublishedOutput.self, from: encoded) == file && file.itemCount == nil)
    }
}

@Suite("Undo of a published folder")
struct FolderUndoTests {
    private struct Saved {
        let box: Sandbox
        let batch = BatchID()
        let output: PublishedOutput
        let history: UndoHistory

        init() async throws {
            box = try Sandbox()
            let trashed = box.dir.appending(path: "trash", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: trashed, withIntermediateDirectories: false)
            let request = try box.request("Report.png", .png, to: .jpg)
            let workspace = try Publisher().claimStaging(for: request)
            let folder = try StagedFolder.make(for: workspace)
            for name in FolderPublishTests.pages { try ScriptedEngine.write("page", named: name, in: folder) }
            output = try Publisher().publish(
                StagedOutput(format: .jpg, url: folder, byteCount: 12, itemCount: 3), for: request)
            history = UndoHistory(
                store: UndoStore(file: box.dir.appending(path: "undo.json")),
                trash: { url in
                    try FileManager.default.moveItem(at: url, to: trashed.appending(path: url.lastPathComponent))
                })
            await history.record(batch, outputs: [output])
        }

        func undo() async throws -> UndoResult { try #require(await history.undo(batch)) }
    }

    @Test func undoTrashesAnUnchangedFolder() async throws {
        let saved = try await Saved()
        #expect(try await saved.undo() == UndoResult(trashed: [saved.output.url], skipped: []))
        #expect(!FileManager.default.fileExists(atPath: saved.output.url.path))
    }

    /// Finder writes one when someone only looks at the folder.
    @Test func lookingAtTheFolderInFinderDoesNotStopUndo() async throws {
        let saved = try await Saved()
        try Data("view settings".utf8).write(to: saved.output.url.appending(path: ".DS_Store"))
        #expect(try await saved.undo() == UndoResult(trashed: [saved.output.url], skipped: []))
    }

    /// An older file of the same size in an item's place: neither the sum of the sizes nor the latest date tells.
    @Test(arguments: ["replaced", "renamed", "swapped names", "linked"])
    func undoLeavesAFolderWhoseItemsChangedPlaces(how: String) async throws {
        let saved = try await Saved()
        let files = FileManager.default
        let items = FolderPublishTests.pages.map { saved.output.url.appending(path: $0) }
        let aside = saved.box.dir.appending(path: "aside.jpg")
        switch how {
        case "replaced":
            try Data("mine".utf8).write(to: aside)
            try files.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: aside.path)
            #expect(rename(aside.path, items[0].path) == 0)
        case "renamed": #expect(rename(items[0].path, saved.output.url.appending(path: "Cover.jpg").path) == 0)
        case "linked":
            #expect(rename(items[0].path, aside.path) == 0)
            try files.createSymbolicLink(at: items[0], withDestinationURL: aside)
        default:
            #expect(rename(items[0].path, aside.path) == 0 && rename(items[1].path, items[0].path) == 0)
            #expect(rename(aside.path, items[1].path) == 0)
        }
        // The folder's own date is put back, so only its items can tell.
        try files.setAttributes([.modificationDate: saved.output.modified], ofItemAtPath: saved.output.url.path)

        let result = try await saved.undo()

        #expect(result.trashed.isEmpty && result.skipped == [UndoSkip(url: saved.output.url, reason: .changed)])
    }

    @Test(arguments: ["added", "removed", "edited"])
    func undoLeavesAFolderThatChanged(how: String) async throws {
        let saved = try await Saved()
        let item = saved.output.url.appending(path: FolderPublishTests.pages[0])
        switch how {
        case "added": try Data("note".utf8).write(to: saved.output.url.appending(path: "Notes.txt"))
        case "removed": try FileManager.default.removeItem(at: item)
        default:  // The same size, in place: only the item's own date tells.
            let handle = try FileHandle(forWritingTo: item)
            try handle.write(contentsOf: Data("PAGE".utf8))
            try handle.close()
        }

        let result = try await saved.undo()

        #expect(result.trashed.isEmpty && result.skipped == [UndoSkip(url: saved.output.url, reason: .changed)])
        #expect(FileManager.default.fileExists(atPath: saved.output.url.path))
    }
}

/// FAT refuses `RENAME_EXCL` and keeps the quarantine in `._` files beside each item; where the runner has no disk
/// images this ends early.
@Suite("A folder is published, undone and cleaned up on FAT")
struct FolderOnFATTests {
    @Test func aFolderGoesThroughEveryStep() async throws {
        let box = try Sandbox()
        let mount = box.dir.appending(path: "mnt", directoryHint: .isDirectory)
        guard DiskImage.attachFAT(image: box.dir.appending(path: "fat.dmg"), mount: mount) else { return }
        defer { DiskImage.detach(mount) }
        let taken = mount.appending(path: "Report JPG Pages", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: taken, withIntermediateDirectories: false)
        let input = try InputItem(
            url: mount.appending(path: "Report.png"), format: .png, byteCount: 4,
            quarantine: Data("0083;65f0a1b2;Safari;".utf8))
        let request = try JobRequest(input: input, operation: .convert(.jpg), destination: mount)
        let publisher = Publisher()
        let fill = { (request: JobRequest) in
            let workspace = try publisher.claimStaging(for: request)
            let folder = try StagedFolder.make(for: workspace)
            for name in FolderPublishTests.pages { try ScriptedEngine.write("page", named: name, in: folder) }
            return (workspace, StagedOutput(format: .jpg, url: folder, byteCount: 12, itemCount: 3))
        }

        let published = try publisher.publish(try fill(request).1, for: request)

        #expect(published.url.lastPathComponent == "Report JPG Pages 2" && published.itemCount == 3)
        #expect(try FileManager.default.contentsOfDirectory(atPath: taken.path).isEmpty)
        for name in FolderPublishTests.pages {
            let item = published.url.appending(path: name)
            #expect(try String(contentsOf: item, encoding: .utf8) == "page")
            #expect(Publisher.quarantine(of: item) == input.quarantine)
        }
        #expect(FileStamp.readOutput(published.url) == UndoOutput(published).stamp)
        let dropped = try JobRequest(input: input, operation: .convert(.jpg), destination: mount)
        try publisher.discard(try fill(dropped).0)
        let left = try FileManager.default.contentsOfDirectory(atPath: mount.path).filter { $0.contains(".zivlet-") }
        #expect(left.isEmpty, "\(left)")
    }
}

/// What the sandboxed worker leaves on such a drive: macOS's own mark on every item, and modes that make each a program.
@Suite("A folder of the sandboxed worker is published on exFAT and FAT32")
struct FolderOnForeignDriveTests {
    @Test(arguments: [DiskImage.FileSystem.exFAT, .fat32])
    func itsItemsAreWholeAndUnmarked(_ fileSystem: DiskImage.FileSystem) throws {
        let box = try Sandbox()
        let (image, mount) = (box.dir.appending(path: "drive.dmg"), box.dir.appending(path: "mnt"))
        try #require(DiskImage.create(fileSystem, image: image, size: "64m") && DiskImage.attach(image, mount: mount))
        defer { DiskImage.detach(mount) }
        let input = try InputItem(url: mount.appending(path: "Report.png"), format: .png, byteCount: 4)
        let request = try JobRequest(input: input, operation: .convert(.jpg), destination: mount)
        let folder = try StagedFolder.make(for: Publisher().claimStaging(for: request))
        for name in FolderPublishTests.pages {
            try ScriptedEngine.write("page", named: name, in: folder)
            let mark = Data("0082;6b37e1aa;W;".utf8)
            let status = mark.withUnsafeBytes {
                setxattr(
                    folder.appending(path: name).path, Publisher.quarantineName, $0.baseAddress, $0.count, 0, 0)
            }
            try #require(status == 0)
        }

        let published = try Publisher().publish(
            StagedOutput(format: .jpg, url: folder, byteCount: 12, itemCount: 3), for: request)

        #expect(published.itemCount == 3 && published.byteCount == 12)
        for name in FolderPublishTests.pages {
            let item = published.url.appending(path: name)
            #expect(try String(contentsOf: item, encoding: .utf8) == "page")
            #expect(Publisher.quarantine(of: item) == nil)
        }
        #expect(!FileManager.default.fileExists(atPath: folder.deletingLastPathComponent().path))
    }
}
