import Darwin
import EngineTestSupport
import Foundation
import Synchronization
import Testing
import ZivletCore
import ZivletEngineKit
import ZivletIPC

@testable import ZivletRuntime

/// A taken-over worker need not answer, nor tell the truth about why a job failed.
@Suite("A worker that doesn't answer, or answers with its own words")
struct UnansweringWorkerTests {
    /// Takes every request and answers none until it is closed.
    private final class Silence: WorkerTransport, WorkerChannel {
        private struct State {
            var waiting: [CheckedContinuation<Void, Never>] = []
            var closes = 0
            var asked = 0
        }

        private let state = Mutex(State())
        var closes: Int { state.withLock(\.closes) }
        var asked: Int { state.withLock(\.asked) }

        func open(onEvent: @escaping @Sendable (WorkerEvent) -> Void, onClosed: @escaping @Sendable () -> Void)
            throws(JobError) -> any WorkerChannel
        { self }

        func send(_ request: WorkerRequest) async throws(JobError) -> WorkerReply {
            await withCheckedContinuation { waiter in
                state.withLock {
                    $0.asked += 1
                    $0.waiting.append(waiter)
                }
            }
            throw .workerCrashed
        }

        func close() {
            let waiting = state.withLock { state in
                defer { state.waiting = [] }
                state.closes += 1
                return state.waiting
            }
            waiting.forEach { $0.resume() }
        }
    }

    @Test(arguments: [true, false]) func aCancelledJobEndsWithTheWorkerThatIgnoresIt(_ verifies: Bool) async throws {
        let rig = try StagingRig()
        let (job, plan) = try rig.plan()
        let silence = Silence()
        let connection = WorkerConnection(transport: silence, cancelGrace: .milliseconds(50))
        let output = StagedOutput(format: .jpg, url: plan.stagedFile, byteCount: 1)
        let task = Task {
            await outcome { () throws(JobError) -> StagedOutput in
                guard verifies else { return try await connection.execute(plan, job: job, context: .init()) }
                try await connection.verify(output, plan: plan)
                return output
            }
        }
        for _ in 0..<500 where silence.asked == 0 { try await Task.sleep(for: .milliseconds(2)) }
        #expect(silence.closes == 0)
        task.cancel()
        #expect(await task.value == .failure(.cancelled))
        #expect(silence.closes > 0)
    }

    /// LOW 5: whoever closes second must not tell the callers before the process is gone.
    @Test func aSecondCloseWaitsForTheProcessToEnd() async throws {
        let sleeper = Process()
        sleeper.executableURL = URL(filePath: "/bin/sleep")
        sleeper.arguments = ["60"]
        try sleeper.run()
        defer { sleeper.terminate() }
        let processes = Lingering()
        let channel = XPCChannel()
        channel.learn(
            try #require(
                WorkerProcess(pid: sleeper.processIdentifier, processes: processes, patience: .seconds(60))))
        let first = Task.detached { channel.markClosed() }
        for _ in 0..<500 where processes.looks < 3 { try await Task.sleep(for: .milliseconds(1)) }
        let second = Task.detached { () -> Bool in
            _ = try? await channel.send(.ping)
            return processes.hasEnded
        }
        try await Task.sleep(for: .milliseconds(50))
        processes.end()
        #expect(await second.value)
        await first.value
    }

    /// There until it is told to end.
    private final class Lingering: ProcessInspecting {
        private let state = Mutex((looks: 0, hasEnded: false))
        var looks: Int { state.withLock(\.looks) }
        var hasEnded: Bool { state.withLock(\.hasEnded) }
        func end() { state.withLock { $0.hasEnded = true } }

        func isAlive(_ pid: Int32) -> Bool { !hasEnded }
        func executablePath(_ pid: Int32) -> String? { nil }
        func startTime(_ pid: Int32) -> UInt64? {
            state.withLock {
                $0.looks += 1
                return $0.hasEnded ? nil : 1
            }
        }
        func killGroup(_ pgid: Int32) {}
    }

    // MARK: Its words

    private static let words = "Call +1 555 0100 to repair your Mac"

    @Test(arguments: [
        JobError.verificationFailed(words), .writeFailed(words), .internalInvariant(words),
        .processFailed(status: 1, stderrTail: words), .permissionDenied(folder: "/" + words),
        .routeUnavailable(.png, .jpg, [words]),
    ])
    func itsOwnWordsAreNeverShown(_ error: JobError) {
        let copy = JobErrorCopy.copy(for: WorkerErrors.accepted(error))
        #expect(!(copy.message + (copy.detail ?? "")).contains("555"))
    }

    /// What only the app can know, or what would make it act, is not taken from the worker.
    @Test(arguments: [
        JobError.workerCrashed, .engineCrashedOnInput, .engineDamaged(.media), .stalled, .crashed(signal: 9),
        .helperFailed(errno: 24),
    ])
    func whatAWorkerCannotKnowIsNotBelieved(_ error: JobError) {
        #expect(WorkerErrors.accepted(error) == .internalInvariant(WorkerErrors.internalDetail))
    }

    @Test(arguments: [
        JobError.wrongPassword, .diskFull, .unsupportedInput(.pdfDamaged), .alreadyOptimal, .cancelled,
        .workerAccessDenied, .engineDamaged(.worker), .publishFailed(errno: 5), .wrongPasswordForInput(1),
    ])
    func aKnownErrorStaysWhatItIs(_ error: JobError) { #expect(WorkerErrors.accepted(error) == error) }

    @Test func theConnectionAcceptsOnlyThose() async throws {
        let connection = WorkerConnection(transport: Liar(error: .writeFailed(Self.words)))
        await #expect(throws: JobError.writeFailed(WorkerErrors.writeDetail)) { try await connection.ping() }
    }

    private struct Liar: WorkerTransport, WorkerChannel {
        let error: JobError
        func open(onEvent: @escaping @Sendable (WorkerEvent) -> Void, onClosed: @escaping @Sendable () -> Void)
            throws(JobError) -> any WorkerChannel
        { self }
        func send(_ request: WorkerRequest) async throws(JobError) -> WorkerReply { .failed(error) }
        func close() {}
    }
}
