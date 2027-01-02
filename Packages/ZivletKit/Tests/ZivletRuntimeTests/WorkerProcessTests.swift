import Darwin
import Foundation
import Testing

@testable import ZivletRuntime

@Suite("The app ends the worker's process")
struct WorkerProcessTests {
    /// A process whose PID was given to another program in the meantime.
    private struct Reused: ProcessInspecting {
        let times = [UInt64(1), 2]
        let asked = Counter()
        func isAlive(_ pid: Int32) -> Bool { true }
        func executablePath(_ pid: Int32) -> String? { nil }
        func startTime(_ pid: Int32) -> UInt64? { times[min(asked.next(), 1)] }
        func killGroup(_ pgid: Int32) {}
    }

    private final class Counter: @unchecked Sendable {
        private var value = -1
        func next() -> Int {
            value += 1
            return value
        }
    }

    private func sleeper() throws -> Process {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sleep")
        process.arguments = ["30"]
        try process.run()
        return process
    }

    @Test func itIsGoneWhenTheCallReturns() throws {
        let sleeper = try sleeper()
        #expect(try #require(WorkerProcess(pid: sleeper.processIdentifier)).end())
        sleeper.waitUntilExit()
        #expect(sleeper.terminationReason == .uncaughtSignal)
    }

    @Test func anotherProcessWithItsNumberIsLeftAlone() throws {
        let sleeper = try sleeper()
        defer { sleeper.terminate() }
        #expect(try #require(WorkerProcess(pid: sleeper.processIdentifier, processes: Reused())).end())
        usleep(200_000)  // `Process` learns of an end a little later.
        #expect(sleeper.isRunning)
    }

    @Test func thisProcessAndNoneAreNoWorker() {
        for pid in [getpid(), 0, 1, -1] { #expect(WorkerProcess(pid: pid) == nil) }
    }
}
