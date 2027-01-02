import Darwin
import Foundation
import Synchronization
import Testing
import ZivletCore
import ZivletEngineKit

@testable import ZivletRuntime

/// A process table for the reaper: which PIDs live and run what; kills are recorded.
final class FakeProcesses: ProcessInspecting {
    let alive: Set<Int32>
    let paths: [Int32: String]
    let starts: [Int32: UInt64]
    let kills = Mutex<[Int32]>([])

    init(alive: Set<Int32> = [], paths: [Int32: String] = [:], starts: [Int32: UInt64] = [:]) {
        self.alive = alive
        self.paths = paths
        self.starts = starts
    }

    func isAlive(_ pid: Int32) -> Bool { alive.contains(pid) }
    func executablePath(_ pid: Int32) -> String? { paths[pid] }
    func startTime(_ pid: Int32) -> UInt64? { starts[pid] }
    func killGroup(_ pgid: Int32) { kills.withLock { $0.append(pgid) } }
    var killed: [Int32] { kills.withLock { $0 } }
}

@Suite("Job records and the orphan reaper")
struct OrphanReaperTests {
    static func store() throws -> (JobRecordStore, Sandbox) {
        let box = try Sandbox()
        return (JobRecordStore(directory: box.dir.appending(path: "Jobs")), box)
    }

    @Test func recordsRoundTripAndCanBeRemoved() throws {
        let (store, box) = try Self.store()
        let record = JobRecord(job: JobID(), ownerPID: 7, stagedFile: box.dir.appending(path: ".zivlet-x.mp4"))
        try store.write(record)
        let running = record.with(childPID: 9, childPath: "/opt/homebrew/bin/ffmpeg", childStart: 1_234)
        try store.write(running)
        #expect(store.all() == [running] && running.childStart == 1_234)
        store.remove(record.job)
        store.remove(record.job)
        #expect(store.all().isEmpty)
    }

    @Test func unreadableRecordsAreDropped() throws {
        let (store, _) = try Self.store()
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        try Data("{".utf8).write(to: store.directory.appending(path: "broken.json"))
        #expect(store.all().isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.directory.path).isEmpty)
    }

    @Test func staleJobsLoseTheirHelperAndTheirStagedFile() throws {
        let (store, box) = try Self.store()
        let staged = try box.file(".zivlet-dead.mp4", "partial")
        try store.write(
            JobRecord(
                job: JobID(), ownerPID: 100, stagedFile: staged, childPID: 200, childPath: "/x/ffmpeg",
                childStart: 42))
        let processes = FakeProcesses(alive: [200], paths: [200: "/x/ffmpeg"], starts: [200: 42])
        let report = OrphanReaper(store: store, processes: processes, currentPID: 1).reap()
        #expect(report == OrphanReaper.Report(killed: 1, removedFiles: 1))
        #expect(processes.killed == [200])
        #expect(!FileManager.default.fileExists(atPath: staged.path) && store.all().isEmpty)
    }

    /// A worker killed while it held a copy of its input leaves it beside the staged file.
    @Test func aStagingFolderLosesTheInputCopyToo() throws {
        let (store, box) = try Self.store()
        let staged = try StagingDirectory.claim(in: box.dir, job: JobID(), ext: "docx")
        let copy = StagedFile.temporary(beside: staged, suffix: "input")
        try Data("the user's text".utf8).write(to: copy)
        try store.write(JobRecord(job: JobID(), ownerPID: 100, stagedFile: staged))
        let report = OrphanReaper(store: store, processes: FakeProcesses(), currentPID: 1).reap()
        #expect(report.removedFiles == 1)
        #expect(!FileManager.default.fileExists(atPath: staged.deletingLastPathComponent().path))
    }

    /// A lock on an external drive that is away at the next launch: the copy of the user's text is still on it.
    @Test func aRecordIsKeptUntilItsDriveIsBack() throws {
        let (store, box) = try Self.store()
        let drive = box.dir.appending(path: "Drive")
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: false)
        let away = box.dir.appending(path: "Away")
        let staged = try StagingDirectory.claim(in: drive, job: JobID(), ext: "docx")
        try Data("the user's text".utf8).write(to: StagedFile.temporary(beside: staged, suffix: "input"))
        try store.write(JobRecord(job: JobID(), ownerPID: 100, stagedFile: staged))
        let reaper = OrphanReaper(store: store, processes: FakeProcesses(), currentPID: 1)

        try FileManager.default.moveItem(at: drive, to: away)
        #expect(reaper.reap() == OrphanReaper.Report(killed: 0, removedFiles: 0))
        #expect(store.all().count == 1, "the drive is away")

        try FileManager.default.moveItem(at: away, to: drive)
        #expect(reaper.reap().removedFiles == 1)
        #expect(try store.all().isEmpty && FileManager.default.contentsOfDirectory(atPath: drive.path).isEmpty)
    }

    /// A copy kept on the boot volume for a drive without owners goes at once, whether or not the drive is there.
    @Test func aCopyOnTheBootVolumeGoesWhileTheDriveIsAway() throws {
        let (store, box) = try Self.store()
        let staged = box.dir.appending(path: "Drive/.zivlet-\(JobID())/staged.docx")
        let folder = PrivateInput.awayFolder(for: staged)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data("the user's text".utf8).write(to: folder.appending(path: ".staged.docx-input"))
        try store.write(JobRecord(job: JobID(), ownerPID: 100, stagedFile: staged))
        _ = OrphanReaper(store: store, processes: FakeProcesses(), currentPID: 1).reap()
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(store.all().count == 1)
    }

    @Test func aDiscardTakesTheCopyOnTheBootVolumeToo() throws {
        let box = try Sandbox()
        let job = JobID()
        let staged = try StagingDirectory.claim(in: box.dir, job: job, ext: "docx")
        let folder = PrivateInput.awayFolder(for: staged)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data("the user's text".utf8).write(to: folder.appending(path: ".staged.docx-input"))
        try Publisher().discard(JobWorkspace(job: job, stagedFile: staged))
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(!FileManager.default.fileExists(atPath: staged.deletingLastPathComponent().path))
    }

    @Test func aRecordIsKeptWhenSomethingCannotBeRemoved() throws {
        let (store, box) = try Self.store()
        let staged = try StagingDirectory.claim(in: box.dir, job: JobID(), ext: "docx")
        let folder = staged.deletingLastPathComponent()
        try store.write(JobRecord(job: JobID(), ownerPID: 100, stagedFile: staged))
        let reaper = OrphanReaper(store: store, processes: FakeProcesses(), currentPID: 1)
        #expect(chmod(folder.path, 0o500) == 0)
        #expect(reaper.reap().removedFiles == 0)
        #expect(store.all().count == 1)
        #expect(chmod(folder.path, 0o700) == 0)
        #expect(reaper.reap().removedFiles == 1)
        #expect(store.all().isEmpty)
    }

    /// A staging folder already gone from a folder that is there needs no second look.
    @Test func aRecordOfCleanStagingIsDropped() throws {
        let (store, box) = try Self.store()
        for name in [".zivlet-gone/staged.docx", ".zivlet-gone.mp4"] {
            try store.write(
                JobRecord(
                    job: JobID(), ownerPID: 100, stagedFile: box.dir.appending(path: name),
                    volume: VolumeIdentity.of(box.dir)))
        }
        let report = OrphanReaper(store: store, processes: FakeProcesses(), currentPID: 1).reap()
        #expect(report.removedFiles == 0 && store.all().isEmpty)
    }

    /// A drive that never comes back must not leave its record for ever.
    @Test func aRecordOfAnAbsentDriveIsDroppedInTheEnd() throws {
        let (store, box) = try Self.store()
        let staged = box.dir.appending(path: "Drive/.zivlet-a/staged.docx")
        try store.write(JobRecord(job: JobID(), ownerPID: 100, stagedFile: staged))
        let reaper = OrphanReaper(store: store, processes: FakeProcesses(), currentPID: 1)
        _ = reaper.reap(now: Date(timeIntervalSinceNow: OrphanReaper.longestKept - 60))
        #expect(store.all().count == 1)
        _ = reaper.reap(now: Date(timeIntervalSinceNow: OrphanReaper.longestKept + 60))
        #expect(store.all().isEmpty)
    }

    /// A worker can close its folder to the app, which opens it again.
    @Test func aFolderTheWorkerClosedIsCleanedToo() throws {
        let box = try Sandbox()
        let staged = try StagingDirectory.claim(in: box.dir, job: JobID(), ext: "docx")
        #expect(chmod(staged.deletingLastPathComponent().path, 0) == 0)
        try StagingDirectory.remove(staged)
        #expect(box.listing.isEmpty)
    }

    /// A folder that cannot be removed may hold a copy of the input; it is not clean.
    @Test func aFolderThatCannotBeRemovedIsNotClean() throws {
        let box = try Sandbox()
        let staged = try StagingDirectory.claim(in: box.dir, job: JobID(), ext: "docx")
        #expect(chmod(box.dir.path, 0o500) == 0)
        defer { chmod(box.dir.path, 0o700) }
        #expect(throws: JobError.self) { try StagingDirectory.remove(staged) }
        #expect(OrphanReaper.removeStaging(staged, volume: nil) == .unfinished)
    }

    /// The app stopped between holding an output and publishing it.
    @Test func aDeadJobsHeldOutputGoesToo() throws {
        let box = try Sandbox()
        try box.file("a.png")
        let request = try box.request("a.png", .png, to: .jpg)
        let output = try box.staged(request, publisher: Publisher())
        _ = try Publisher().hold(output, for: request)
        #expect(box.listing == [".zivlet-\(request.id)", ".zivlet-\(request.id).out", "a.png"])
        #expect(OrphanReaper.removeStaging(output.url, volume: nil) == .removed)
        #expect(box.listing == ["a.png"])
    }

    /// A sandboxed helper is spawned as sandbox-exec, which then executes ffmpeg in the same process: the record can
    /// hold the launcher's path while the process now runs one of Zivlet's helpers. Same PID and start time.
    @Test(arguments: [
        ("/x/Helpers/ffmpeg", true), ("/x/Helpers/ffprobe", true), ("/usr/bin/sandbox-exec", true),
        ("/bin/zsh", false),
    ])
    func aHelperRecordedAsItsSandboxLauncherIsStillReaped(now: String, reaped: Bool) throws {
        let (store, box) = try Self.store()
        try store.write(
            JobRecord(
                job: JobID(), ownerPID: 100, stagedFile: box.dir.appending(path: ".zivlet-s"), childPID: 200,
                childPath: "/usr/bin/sandbox-exec", childStart: 42))
        let processes = FakeProcesses(alive: [200], paths: [200: now], starts: [200: 42])
        #expect(OrphanReaper(store: store, processes: processes, currentPID: 1).reap().killed == (reaped ? 1 : 0))
    }

    @Test func aRecycledPIDRunningSomethingElseIsLeftAlone() throws {
        let (store, box) = try Self.store()
        try store.write(
            JobRecord(
                job: JobID(), ownerPID: 100, stagedFile: box.dir.appending(path: ".zivlet-a"), childPID: 200,
                childPath: "/x/ffmpeg"))
        let processes = FakeProcesses(alive: [200], paths: [200: "/Applications/Mail.app/Contents/MacOS/Mail"])
        #expect(OrphanReaper(store: store, processes: processes, currentPID: 1).reap().killed == 0)
        #expect(processes.killed.isEmpty)
    }

    @Test func jobsOfAnotherLiveInstanceAreKept() throws {
        let (store, box) = try Self.store()
        let staged = try box.file(".zivlet-live.mp4")
        try store.write(JobRecord(job: JobID(), ownerPID: 100, stagedFile: staged))
        let report = OrphanReaper(store: store, processes: FakeProcesses(alive: [100]), currentPID: 1).reap()
        #expect(report == OrphanReaper.Report(killed: 0, removedFiles: 0))
        #expect(store.all().count == 1 && FileManager.default.fileExists(atPath: staged.path))
    }

    @Test func onlyHiddenStagingFilesAreEverDeleted() throws {
        let (store, box) = try Self.store()
        let precious = try box.file("Holiday.mov")
        try store.write(JobRecord(job: JobID(), ownerPID: 100, stagedFile: precious))
        _ = OrphanReaper(store: store, processes: FakeProcesses(), currentPID: 1).reap()
        #expect(FileManager.default.fileExists(atPath: precious.path))
    }

    @Test func aLiveSleepChildIsReapedForReal() async throws {
        let (store, box) = try Self.store()
        let pid = Mutex<Int32>(0)
        let child = Task {
            try await SubprocessRunner().run(
                SubprocessRequest(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"]),
                onSpawn: { spawned in pid.withLock { $0 = spawned } })
        }
        while pid.withLock({ $0 }) == 0 { try await Task.sleep(for: .milliseconds(10)) }
        let sleeper = pid.withLock { $0 }
        let path = try #require(SystemProcesses().executablePath(sleeper))
        let staged = try box.file(".zivlet-sleep.mp4")
        let deadOwner = Int32.max
        let start = try #require(SystemProcesses().startTime(sleeper))
        try store.write(
            JobRecord(
                job: JobID(), ownerPID: deadOwner, stagedFile: staged, childPID: sleeper, childPath: path,
                childStart: start))
        #expect(OrphanReaper(store: store).reap() == OrphanReaper.Report(killed: 1, removedFiles: 1))
        #expect(try await child.value.termination == .signaled(SIGKILL))
        #expect(!SystemProcesses().isAlive(sleeper))
    }

    /// The PID was recycled by another process of the same executable; its start time gives it away.
    @Test func aPIDThatNowBelongsToAnotherProcessIsNotKilled() async throws {
        let (store, box) = try Self.store()
        let pid = Mutex<Int32>(0)
        let child = Task {
            try await SubprocessRunner().run(
                SubprocessRequest(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"]),
                onSpawn: { spawned in pid.withLock { $0 = spawned } })
        }
        while pid.withLock({ $0 }) == 0 { try await Task.sleep(for: .milliseconds(10)) }
        let sleeper = pid.withLock { $0 }
        defer { kill(sleeper, SIGKILL) }
        let path = try #require(SystemProcesses().executablePath(sleeper))
        let start = try #require(SystemProcesses().startTime(sleeper))
        try store.write(
            JobRecord(
                job: JobID(), ownerPID: Int32.max, stagedFile: box.dir.appending(path: ".zivlet-x"),
                childPID: sleeper, childPath: path, childStart: start - 1_000_000))
        #expect(OrphanReaper(store: store).reap().killed == 0)
        #expect(SystemProcesses().isAlive(sleeper))
        kill(sleeper, SIGKILL)
        _ = try? await child.value
    }

    @Test func aRecordWithoutAStartTimeNeverKills() throws {
        let (store, box) = try Self.store()
        try store.write(
            JobRecord(
                job: JobID(), ownerPID: 100, stagedFile: box.dir.appending(path: ".zivlet-a"), childPID: 200,
                childPath: "/x/ffmpeg"))
        let processes = FakeProcesses(alive: [200], paths: [200: "/x/ffmpeg"], starts: [200: 42])
        #expect(OrphanReaper(store: store, processes: processes, currentPID: 1).reap().killed == 0)
    }

    @Test func thisProcessHasAStableStartTime() throws {
        let first = try #require(SystemProcesses().startTime(getpid()))
        #expect(SystemProcesses().startTime(getpid()) == first && first > 0)
        #expect(SystemProcesses().startTime(-1) == nil)
    }
}
