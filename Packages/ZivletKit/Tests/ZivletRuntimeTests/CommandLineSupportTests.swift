import EngineTestSupport
import EngineVision
import Foundation
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import ZivletRuntime

@Suite("What the command-line tool needs of the runtime")
struct CommandLineSupportTests {
    @Test func aRequiredWorkerThatIsMissingFailsTheJobAndNothingRunsHere() async throws {
        let rig = try SelectionRig()
        let engine = WorkerRoutedEngine(
            local: rig.local, selection: try rig.selection(bundle: false))
        let box = try Sandbox()
        try box.file("a.png")
        let request = try box.request("a.png", .png, to: .jpg)
        let workspace = try Publisher().claimStaging(for: request)
        await #expect(throws: JobError.engineMissing(.worker)) {
            try await engine.prepare(request, workspace: workspace)
        }
        let plan = try await rig.local.prepare(request, workspace: workspace)
        await #expect(throws: JobError.engineMissing(.worker)) {
            try await engine.execute(plan, context: ExecutionContext())
        }
        #expect(rig.local.executeCount == 0)
    }

    @Test func aRequiredWorkerThatIsThereRunsTheJob() async throws {
        let rig = try SelectionRig()
        let engine = WorkerRoutedEngine(local: rig.local, selection: try rig.selection())
        let box = try Sandbox()
        try box.file("a.png")
        let request = try box.request("a.png", .png, to: .jpg)
        let plan = try await engine.prepare(request, workspace: try Publisher().claimStaging(for: request))
        _ = try await engine.execute(plan, context: ExecutionContext())
        #expect(rig.worker.executeCount == 1 && rig.local.executeCount == 0)
    }

    @Test func resultsGoToTheFolderThatWasAskedFor() throws {
        let box = try Sandbox()
        let (first, second) = (try box.media("a.heic"), try box.media("b.heic"))
        let out = box.dir.appending(path: "out", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let factory = JobRequestFactory(fallbackFolder: box.dir).with(outputFolders: [first: out])
            .with(fallbackFolder: box.dir)
        let plan = factory.requests(for: [first, second], target: .png)
        #expect(plan.requests.map(\.destination.lastPathComponent) == ["out", box.dir.lastPathComponent])
    }

    @Test func aFolderThatWasAskedForIsNeverSwappedForAnother() throws {
        let box = try Sandbox()
        let file = try box.media("a.heic")
        let gone = box.dir.appending(path: "gone", directoryHint: .isDirectory)
        let plan = JobRequestFactory(fallbackFolder: box.dir).with(outputFolders: [file: gone])
            .requests(for: [file], target: .png)
        #expect(plan.requests.map(\.destination) == [gone])
    }

    @Test(arguments: [
        (TextError.pdfLocked, "This PDF is locked." as String?),
        (.unreadable, "This file couldn't be read. It may be damaged."),
        (.tooManyFiles(limit: 5), "Copy Text reads up to 5 files at a time."),
        (.recognitionFailed("x"), "Zivlet couldn't read the text in this file."), (.cancelled, nil),
    ])
    func aTextErrorHasTheAppsSentence(_ error: TextError, _ sentence: String?) {
        #expect(ReadingErrorCopy.sentence(error) == sentence)
    }

    @Test(arguments: [
        (CodeError.pdfLocked, "Needs a password." as String?), (.unreadable, "This file couldn't be read."),
        (.unavailable, "Reading codes isn't available right now."), (.cancelled, nil),
    ])
    func aCodeErrorHasTheAppsSentence(_ error: CodeError, _ sentence: String?) {
        #expect(ReadingErrorCopy.sentence(error) == sentence)
    }
}

@Suite("The app and the command-line tool clean up after themselves only")
struct TwoOwnersReaperTests {
    /// `owner`'s running job: its record and its staging folder.
    private func job(of owner: Int32, in box: Sandbox, _ store: JobRecordStore) throws -> (JobRecord, URL) {
        let id = JobID()
        let staged = try StagingDirectory.claim(in: box.dir, job: id, ext: "png")
        let record = JobRecord(job: id, ownerPID: owner, stagedFile: staged)
        try store.write(record)
        return (record, staged.deletingLastPathComponent())
    }

    @Test(arguments: [(Int32(100), Int32(200)), (200, 100)])
    func aLivingOwnersFolderIsLeftAloneWhicheverOfTheTwoCleansUp(_ other: Int32, _ reaping: Int32) throws {
        let (store, box) = try OrphanReaperTests.store()
        let (record, folder) = try job(of: other, in: box, store)
        let processes = FakeProcesses(alive: [other, reaping], paths: [:], starts: [:])
        let report = OrphanReaper(store: store, processes: processes, currentPID: reaping).reap()
        #expect(report == OrphanReaper.Report(killed: 0, removedFiles: 0))
        #expect(FileManager.default.fileExists(atPath: folder.path) && store.all() == [record])
    }

    @Test func aDeadOwnersFolderIsRemovedByTheOther() throws {
        let (store, box) = try OrphanReaperTests.store()
        let (_, folder) = try job(of: 100, in: box, store)
        let processes = FakeProcesses(alive: [200], paths: [:], starts: [:])
        _ = OrphanReaper(store: store, processes: processes, currentPID: 200).reap()
        #expect(!FileManager.default.fileExists(atPath: folder.path) && store.all().isEmpty)
    }

    @Test func aProcessThatMustEndCleansUpItsOwnJobsOnly() throws {
        let (store, box) = try OrphanReaperTests.store()
        let (_, mine) = try job(of: 200, in: box, store)
        let (other, dead) = try job(of: 100, in: box, store)
        let processes = FakeProcesses(alive: [200], paths: [:], starts: [:])
        OrphanReaper(store: store, processes: processes, currentPID: 200).reapOwn(within: .seconds(5))
        #expect(!FileManager.default.fileExists(atPath: mine.path))
        #expect(FileManager.default.fileExists(atPath: dead.path) && store.all() == [other])
    }

    @Test func aRealSecondProcessCountsAsAlive() throws {
        let (store, box) = try OrphanReaperTests.store()
        let other = Process()
        other.executableURL = URL(filePath: "/bin/sleep")
        other.arguments = ["30"]
        try other.run()
        defer { other.terminate() }
        let (record, folder) = try job(of: other.processIdentifier, in: box, store)
        _ = OrphanReaper(store: store).reap()
        #expect(FileManager.default.fileExists(atPath: folder.path) && store.all() == [record])
    }
}
