import Darwin
import Foundation

/// The worker process behind one session, so that the app can end it: what it was given is taken away for
/// certain only with the process, and a taken-over worker need not exit by itself. Its PID is what the worker said
/// before it was given any file, so it is the truth.
struct WorkerProcess: Sendable {
    private static let pause: useconds_t = 1_000

    private let pid: Int32
    private let started: UInt64
    private let processes: any ProcessInspecting
    private let patience: Duration

    /// Nil when there is no such process, or it is this one.
    init?(pid: Int32, processes: any ProcessInspecting = SystemProcesses(), patience: Duration = .seconds(1)) {
        guard pid > 1, pid != getpid(), let started = processes.startTime(pid) else { return nil }
        self.pid = pid
        self.started = started
        self.processes = processes
        self.patience = patience
    }

    /// Kills it, if it is still the same process, and waits until it is gone. False when it is not.
    @discardableResult
    func end() -> Bool {
        guard processes.startTime(pid) == started else { return true }
        kill(pid, SIGKILL)
        let deadline = ContinuousClock.now + patience
        while processes.startTime(pid) == started {
            guard ContinuousClock.now < deadline else { return false }
            usleep(Self.pause)
        }
        return true
    }
}
