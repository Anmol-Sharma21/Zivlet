import Foundation
import Synchronization
import Testing
import ZivletCore

@testable import ZivletRuntime

/// Looking at one process hangs until it is let go, as a file call on a network mount that does not answer does.
private final class HangingProcesses: ProcessInspecting {
    static let hangs: Int32 = 200
    let gate = DispatchSemaphore(value: 0)

    func isAlive(_ pid: Int32) -> Bool { false }
    func executablePath(_ pid: Int32) -> String? { nil }
    func startTime(_ pid: Int32) -> UInt64? {
        if pid == Self.hangs { gate.wait() }
        return nil
    }
    func killGroup(_ pgid: Int32) {}
}

@Suite("The orphan reaper beside a running app")
struct BackgroundReapTests {
    private let box: Sandbox
    private let store: JobRecordStore

    init() throws { (store, box) = try OrphanReaperTests.store() }

    private func job(owner: Int32, child: Int32? = nil) throws -> URL {
        let job = JobID()
        let staged = try StagingDirectory.claim(in: box.dir, job: job, ext: "docx")
        try store.write(
            JobRecord(
                job: job, ownerPID: owner, stagedFile: staged, childPID: child, childPath: "/x/ffmpeg", childStart: 1,
                volume: VolumeIdentity.of(box.dir)))
        return staged
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    private func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
    }

    @Test(.timeLimit(.minutes(1)))
    func aHangHoldsUpNeitherTheLaunchNorOtherJobsAndNewJobsAreLeftAlone() async throws {
        let hung = try job(owner: 100, child: HangingProcesses.hangs)
        let others = try (0..<3).map { _ in try job(owner: 100) }
        // A record of a launch before the last restart of this Mac can hold this process's number.
        let reused = try job(owner: getpid())
        let processes = HangingProcesses()
        defer { processes.gate.signal() }
        let reports = Mutex<[OrphanReaper.Report]>([])

        OrphanReaper(store: store, processes: processes).reapInBackground { report in
            reports.withLock { $0.append(report) }
        }
        let new = try job(owner: getpid())

        try await wait { reports.withLock { $0.count } == 4 }
        #expect((others + [reused]).allSatisfy { !exists($0.deletingLastPathComponent()) })
        #expect(exists(hung), "it still hangs")
        processes.gate.signal()
        try await wait { reports.withLock { $0.count } == 5 }
        #expect(!exists(hung.deletingLastPathComponent()))
        #expect(exists(new), "a job of this session is not touched")
        #expect(store.all().map(\.stagedFile) == [new])
        #expect(reports.withLock { $0.map(\.removedFiles) } == [1, 1, 1, 1, 1])
    }
}
