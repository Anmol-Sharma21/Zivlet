import Dispatch
import Foundation
import Synchronization
@preconcurrency import XPC
import ZivletCore
import ZivletIPC
import os

/// One XPC session as a `WorkerChannel`. It keeps its own table of calls in flight and fails them when the session
/// ends or the app closes it, so the contract holds whether or not XPC still calls their reply handlers.
final class XPCChannel: WorkerChannel, @unchecked Sendable {
    typealias Waiter = CheckedContinuation<Result<WorkerReply, JobError>, Never>

    private struct State {
        var session: XPCSession?
        var closed = false
        var waiting: [UUID: Waiter] = [:]
        var sent = 0
        var introduction: Task<Result<Void, JobError>, Never>?
        var process: WorkerProcess?
    }

    private static let logger = Logger(subsystem: "app.zivlet.Zivlet", category: "scheduler")
    private let state = Mutex(State())
    /// Held while the worker's process is being ended, so that no one is told before it is gone.
    private let ending = Mutex(())
    private let access: WorkerAccessProvider?
    private let isOwnProcess: Bool
    private let idleLimit: TimeInterval

    /// `isOwnProcess`: the worker is a process of its own, which ends with the session.
    init(
        access: WorkerAccessProvider? = nil, isOwnProcess: Bool = false,
        idleLimit: TimeInterval = XPCSessionFactory.idleLimit
    ) {
        self.access = access
        self.isOwnProcess = isOwnProcess
        self.idleLimit = idleLimit
    }

    func attach(_ session: XPCSession) {
        state.withLock { $0.session = session }
    }

    /// The session ended: every call in flight fails with `.workerCrashed`, after the process is gone, so that the
    /// next session gets a new one and a retry can't meet the old one. That holds for whoever closes it second too.
    func markClosed() {
        ending.withLock { _ in
            let process = state.withLock { state in
                state.closed = true
                defer { state.process = nil }
                return state.process
            }
            if let process, !process.end() { Self.logger.fault("The worker process did not end") }
        }
        let waiting = state.withLock { state in
            defer { state.waiting = [:] }
            return Array(state.waiting.values)
        }
        waiting.forEach { $0.resume(returning: .failure(.workerCrashed)) }
    }

    func send(_ request: WorkerRequest) async throws(JobError) -> WorkerReply {
        try await introduced()
        guard let access else { return try await send(WorkerCall(request)) }
        let reply = try await send(try await access.call(for: request))
        do {
            try access.ledger.check(reply, to: request)
        } catch {
            Self.logger.error("The worker named files that are not the job's; ending it")
            close()
            throw error
        }
        return reply
    }

    /// Learns which process the worker is, once, before it gets its first file.
    private func introduced() async throws(JobError) {
        guard isOwnProcess else { return }
        let introduction = state.withLock { state in
            if let known = state.introduction { return known }
            let new = Task { await self.introduce() }
            state.introduction = new
            return new
        }
        try await introduction.value.get()
    }

    private func introduce() async -> Result<Void, JobError> {
        do throws(JobError) {
            let reply = try await send(WorkerCall(.ping))
            if case .failed(let error) = reply { return .failure(error) }
            guard case .pong(let pid, _) = reply, let process = WorkerProcess(pid: pid) else {
                return .failure(.workerCrashed)
            }
            learn(process)
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    /// The process to end with the session.
    func learn(_ process: WorkerProcess) { state.withLock { $0.process = process } }

    private func endIfIdle(since sent: Int) {
        let isIdle = state.withLock { !$0.closed && $0.waiting.isEmpty && $0.sent == sent }
        guard isIdle else { return }
        Self.logger.notice("The worker did not exit when idle; ending it")
        close()
    }

    private func send(_ message: WorkerCall) async throws(JobError) -> WorkerReply {
        let call = UUID()
        let result = await withCheckedContinuation { (waiter: Waiter) in
            let session = state.withLock { state -> XPCSession? in
                guard !state.closed, let session = state.session else { return nil }
                state.waiting[call] = waiter
                state.sent += 1
                return session
            }
            guard let session else {
                ending.withLock { _ in }  // A session that is closing: the caller may open the next one.
                return waiter.resume(returning: .failure(.workerCrashed))
            }
            do {
                try session.send(Envelope(message)) { (reply: Result<XPCReceivedMessage, XPCRichError>) in
                    self.finish(call, with: Self.decode(reply))
                }
            } catch {
                finish(call, with: .failure(.workerCrashed))
            }
        }
        return try result.get()
    }

    private func finish(_ call: UUID, with result: Result<WorkerReply, JobError>) {
        let (waiter, sent) = state.withLock { state in
            (state.waiting.removeValue(forKey: call), state.waiting.isEmpty ? state.sent : nil)
        }
        waiter?.resume(returning: result)
        guard let sent else { return }
        DispatchQueue.global().asyncAfter(deadline: .now() + idleLimit) { [weak self] in
            self?.endIfIdle(since: sent)
        }
    }

    func close() {
        let session = state.withLock(\.session)
        markClosed()
        session?.cancel(reason: "The app closed its worker session.")
    }

    static func decode(_ reply: Result<XPCReceivedMessage, XPCRichError>) -> Result<WorkerReply, JobError> {
        guard case .success(let message) = reply else { return .failure(.workerCrashed) }
        do {
            return .success(try message.decode(as: Envelope<WorkerReply>.self).body)
        } catch let error as WorkerProtocolError {
            return .failure(error.jobError)
        } catch {
            return .failure(.internalInvariant("The app could not read the worker's reply."))
        }
    }
}
