import Dispatch
import Foundation
import Synchronization
@preconcurrency import XPC
import ZivletCore
import ZivletIPC
import os

/// The worker's XPC glue: accepts sessions, decodes each `Envelope<WorkerRequest>`, answers through
/// `WorkerService` on a concurrent queue (`handoffReply`, so a long step never blocks the session's queue and a
/// cancel can arrive meanwhile) and sends `WorkerEvent`s over the same session while the step runs. The reply goes on
/// the request's reply port, so the app may see an event after it (events are best-effort). A message of another
/// protocol version is answered `.failed(.engineDamaged(.worker))`, and so is every one when the worker is not
/// confined:
/// it then reads no file at all. The access a request brings is open while its step runs.
public enum WorkerXPCHost {
    static let logger = Logger(subsystem: "app.zivlet.Zivlet", category: "scheduler")
    static let replies = DispatchQueue(label: "app.zivlet.Zivlet.Worker.replies", attributes: .concurrent)

    /// The named service in the worker bundle, with the app's peer requirement.
    public static func listen(service: WorkerService, isConfined: Bool, requirement: PeerRequirementSpec) throws
        -> XPCListener
    {
        try XPCListener(service: WorkerPeerPolicy.workerServiceName, requirement: requirement.xpcRequirement) {
            request in accept(request, service: service, isConfined: isConfined)
        }
    }

    /// An anonymous listener in this process, for tests: connect with `XPCSession(endpoint:)`.
    public static func anonymous(service: WorkerService, isConfined: Bool = true) -> XPCListener {
        XPCListener { request in accept(request, service: service, isConfined: isConfined) }
    }

    static func accept(_ request: XPCListener.IncomingSessionRequest, service: WorkerService, isConfined: Bool)
        -> XPCListener.IncomingSessionRequest.Decision
    {
        let session = SessionBox()
        let id = WorkerSessionID()
        let (decision, accepted) = request.accept(
            incomingMessageHandler: { (message: XPCReceivedMessage) -> (any Encodable)? in
                guard isConfined else { return Envelope(WorkerReply.failed(.engineDamaged(.worker))) }
                return answer(message, service: service, session: session, id: id)
            },
            cancellationHandler: { _ in
                logger.notice("The app ended its worker session")
                Task { await service.endSession(id) }
            })
        session.set(accepted)
        return decision
    }

    private static func answer(
        _ message: XPCReceivedMessage, service: WorkerService, session: SessionBox, id: WorkerSessionID
    ) -> (any Encodable)? {
        let call: WorkerCall
        do {
            call = try message.decode(as: Envelope<WorkerCall>.self).body
        } catch let error as WorkerProtocolError {
            return Envelope(WorkerReply.failed(error.jobError))
        } catch {
            logger.error("Undecodable worker request: \(String(describing: error), privacy: .private)")
            return Envelope(WorkerReply.failed(.internalInvariant("The worker could not read a request.")))
        }
        let pending = PendingReply(message)
        return message.handoffReply(to: replies) {
            let reply = blockingHandle(call, service: service, session: id) { event in
                session.send(Envelope(event))
            }
            pending.message.reply(Envelope(reply))
        }
    }

    /// Runs the async handler and waits for it on this (GCD) thread, never on the cooperative pool.
    private static func blockingHandle(
        _ call: WorkerCall, service: WorkerService, session: WorkerSessionID,
        events: @escaping WorkerService.EventSink
    ) -> WorkerReply {
        let scope: AccessScope
        do { scope = try AccessScope.open(call.access) } catch { return .failed(error) }
        defer { scope.close() }
        let done = DispatchSemaphore(value: 0)
        let result = Mutex(WorkerReply.failed(.internalInvariant("The worker gave no reply.")))
        Task {
            let reply = await service.handle(call.request, session: session, events: events)
            result.withLock { $0 = reply }
            done.signal()
        }
        done.wait()
        return result.withLock { $0 }
    }
}

/// The accepted session, set once right after `accept` returns (before any message is delivered).
final class SessionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var session: XPCSession?

    func set(_ session: XPCSession) {
        lock.withLock { self.session = session }
    }

    func send(_ envelope: Envelope<WorkerEvent>) {
        let session = lock.withLock { self.session }
        do {
            try session?.send(envelope)
        } catch {
            WorkerXPCHost.logger.error("Worker event not sent: \(String(describing: error), privacy: .private)")
        }
    }
}

/// `XPCReceivedMessage` is not `Sendable`; it is only used again to send its one reply.
struct PendingReply: @unchecked Sendable {
    let message: XPCReceivedMessage

    init(_ message: XPCReceivedMessage) { self.message = message }
}
