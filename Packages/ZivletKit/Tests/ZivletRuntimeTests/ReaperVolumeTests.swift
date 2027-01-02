import Foundation
import TestSupport
import Testing
import ZivletCore

@testable import ZivletRuntime

/// Where a job's staging was is a path, and a path can come to mean another volume.
@Suite("The orphan reaper and the volume a job was on", .serialized)
struct ReaperVolumeTests {
    private let box: Sandbox
    private let store: JobRecordStore
    private let reaper: OrphanReaper

    init() throws {
        (store, box) = try OrphanReaperTests.store()
        reaper = OrphanReaper(store: store, processes: FakeProcesses(), currentPID: 1)
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    /// A job that stopped with plaintext in its staging folder.
    private func crashedJob(in folder: URL, volume: UUID?) throws -> URL {
        let job = JobID()
        let staged = try StagingDirectory.claim(in: folder, job: job, ext: "docx")
        try Data("the unlocked text".utf8).write(to: staged)
        try store.write(JobRecord(job: job, ownerPID: 100, stagedFile: staged, volume: volume))
        return staged
    }

    @Test func aVolumeIsKnownAgain() throws {
        let inner = box.dir.appending(path: "inner")
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: false)
        #expect(VolumeIdentity.of(box.dir) != nil && VolumeIdentity.of(inner) == VolumeIdentity.of(box.dir))
        #expect(VolumeIdentity.of(box.dir.appending(path: "none")) == nil)
    }

    /// The whole story with two real volumes: the drive goes, its mount folder stays, another drive takes its place,
    /// and at last it is back.
    @Test func nothingIsDoneUntilTheSameVolumeIsBack() throws {
        let (mount, drive, other) = (
            box.dir.appending(path: "mnt"), box.dir.appending(path: "drive.dmg"), box.dir.appending(path: "other.dmg")
        )
        try #require(DiskImage.create(.fat, image: drive) && DiskImage.create(.hfsPlus, image: other))
        try #require(DiskImage.attach(drive, mount: mount), "no disk image was attached")
        defer { DiskImage.detach(mount) }
        let volume = try #require(VolumeIdentity.of(mount))
        let staged = try crashedJob(in: mount, volume: volume)

        DiskImage.detach(mount)
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        #expect(reaper.reap().removedFiles == 0)
        #expect(store.all().count == 1, "only the mount folder is there")

        try #require(DiskImage.attach(other, mount: mount))
        #expect(VolumeIdentity.of(mount) != volume)
        try FileManager.default.createDirectory(
            at: staged.deletingLastPathComponent(), withIntermediateDirectories: false)
        try Data("someone's".utf8).write(to: staged)
        #expect(reaper.reap().removedFiles == 0)
        #expect(store.all().count == 1, "another volume is there")
        #expect(exists(staged), "nothing is deleted on another volume")

        DiskImage.detach(mount)
        try #require(DiskImage.attach(drive, mount: mount))
        #expect(exists(staged))
        #expect(reaper.reap().removedFiles == 1)
        #expect(!exists(staged.deletingLastPathComponent()) && store.all().isEmpty)
    }

    /// Without a UUID only the folder itself, named after its job, shows that the volume is the right one.
    @Test func withoutAVolumeOnlyAFoundFolderEndsTheRecord() throws {
        let staged = try crashedJob(in: box.dir, volume: nil)
        let hidden = box.dir.appending(path: "hidden")
        try FileManager.default.moveItem(at: staged.deletingLastPathComponent(), to: hidden)
        #expect(reaper.reap().removedFiles == 0)
        #expect(store.all().count == 1, "it may be on a volume that is away")
        try FileManager.default.moveItem(at: hidden, to: staged.deletingLastPathComponent())
        #expect(reaper.reap().removedFiles == 1)
        #expect(!exists(staged.deletingLastPathComponent()) && store.all().isEmpty)
    }

    /// The volume had a UUID and the one there now has none or another: not the same.
    @Test func aVolumeThatCannotBeRecognisedIsLeftAlone() throws {
        let staged = try crashedJob(in: box.dir, volume: UUID())
        #expect(reaper.reap().removedFiles == 0)
        #expect(exists(staged) && store.all().count == 1)
        _ = reaper.reap(now: Date(timeIntervalSinceNow: OrphanReaper.longestKept + 60))
        #expect(exists(staged) && store.all().isEmpty, "after 90 days the record goes, and the files stay")
    }

    @Test func recordsFromBeforeThereWereVolumesAreRead() throws {
        let staged = try crashedJob(in: box.dir, volume: UUID())
        let record = try #require(store.all().first)
        let file = store.directory.appending(path: "\(record.job).json")
        var json = try #require(
            JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        #expect(json.removeValue(forKey: "volume") != nil)
        try JSONSerialization.data(withJSONObject: json).write(to: file)
        #expect(try #require(store.all().first).volume == nil)
        #expect(reaper.reap().removedFiles == 1)
        #expect(!exists(staged) && store.all().isEmpty)
    }

    @Test func theVolumeStaysWhenAHelperIsNoted() {
        let volume = UUID()
        let record = JobRecord(job: JobID(), ownerPID: 1, stagedFile: box.dir, volume: volume)
        #expect(record.with(childPID: 2, childPath: nil, childStart: nil).volume == volume)
    }
}
