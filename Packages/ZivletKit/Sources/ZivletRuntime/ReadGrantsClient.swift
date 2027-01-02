import Foundation
import Synchronization
@preconcurrency import XPC
import ZivletCore
import ZivletIPC
import os

/// Asks ZivletGrants.xpc for read-only grants. Each call has its own session, so a helper that macOS ended in between
/// is started again; one that ends during a call is asked once more.
struct ReadGrantsClient: ReadGranting {
    enum Target: @unchecked Sendable {
        case service(PeerRequirementSpec)
        case endpoint(XPCEndpoint)
    }

    private static let attempts = 2
    static let logger = Logger(subsystem: "app.zivlet.Zivlet", category: "scheduler")
    let target: Target

    func grants(for paths: [String]) async throws(JobError) -> [FileGrant?] {
        for _ in 1...Self.attempts {
            if Task.isCancelled { throw .cancelled }
            if let grants = await ask(ReadGrantRequest(paths: paths)) { return grants }
        }
        if Task.isCancelled { throw .cancelled }
        Self.logger.error("The grants helper gave no answer")
        throw .workerAccessDenied
    }

    private func ask(_ request: ReadGrantRequest) async -> [FileGrant?]? {
        let call = Call()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (waiter: CheckedContinuation<[FileGrant?]?, Never>) in
                call.wait(waiter)
                do {
                    let session = try open { call.finish(nil) }
                    call.hold(session)
                    try session.send(Envelope(request)) { (reply: Result<XPCReceivedMessage, XPCRichError>) in
                        call.finish(Self.decode(reply))
                    }
                } catch {
                    Self.logger.error(
                        "The grants helper was not reached: \(String(describing: error), privacy: .private)")
                    call.finish(nil)
                }
            }
        } onCancel: {
            call.finish(nil)
        }
    }

    private func open(onEnd: @escaping @Sendable () -> Void) throws -> XPCSession {
        switch target {
        case .service(let requirement):
            try XPCSession(
                xpcService: WorkerPeerPolicy.grantsIdentifier, requirement: requirement.xpcRequirement,
                cancellationHandler: { _ in onEnd() })
        case .endpoint(let endpoint): try XPCSession(endpoint: endpoint, cancellationHandler: { _ in onEnd() })
        }
    }

    private static func decode(_ reply: Result<XPCReceivedMessage, XPCRichError>) -> [FileGrant?]? {
        guard case .success(let message) = reply else { return nil }
        return (try? message.decode(as: Envelope<ReadGrantReply>.self))?.body.grants
    }
}

/// One question: its waiter is resumed once, and its session closed with it.
private final class Call: @unchecked Sendable {
    private struct State {
        var waiter: CheckedContinuation<[FileGrant?]?, Never>?
        var session: XPCSession?
        var finished = false
    }

    private let state = Mutex(State())

    func wait(_ waiter: CheckedContinuation<[FileGrant?]?, Never>) {
        let isLate = state.withLock { state in
            if !state.finished { state.waiter = waiter }
            return state.finished
        }
        if isLate { waiter.resume(returning: nil) }
    }

    func hold(_ session: XPCSession) {
        let isLate = state.withLock { state in
            if !state.finished { state.session = session }
            return state.finished
        }
        if isLate { session.cancel(reason: "The question was cancelled.") }
    }

    func finish(_ grants: [FileGrant?]?) {
        let (waiter, session) = state.withLock { state in
            defer { state = State(finished: true) }
            return (state.waiter, state.session)
        }
        waiter?.resume(returning: grants)
        session?.cancel(reason: "The question was answered.")
    }
}
