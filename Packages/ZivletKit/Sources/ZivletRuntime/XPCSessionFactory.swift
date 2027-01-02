import Dispatch
import Foundation
import Synchronization
@preconcurrency import XPC
import ZivletCore
import ZivletIPC
import os

/// The app's XPC transport to `ZivletWorker.xpc`. Each session gets its own serial queue, so the
/// worker's events arrive in the order it sent them. A reply travels on the request's own reply port, so XPC does not
/// order it against the events: an event may come after the reply of its step. Any end of the session fails the
/// calls in flight with `.workerCrashed`; a reply of another protocol version is a damaged worker.
public struct XPCSessionFactory: WorkerTransport {
    enum Target: @unchecked Sendable {
        case service(String, PeerRequirementSpec)
        case endpoint(XPCEndpoint)
    }

    static let logger = Logger(subsystem: "app.zivlet.Zivlet", category: "scheduler")
    static let idleLimit: TimeInterval = 90
    let target: Target
    /// Nil only for a test listener, whose requests then bring no access.
    let access: WorkerAccessProvider?
    /// The worker exits after 60 s without work; one that has not by now is ended.
    let idleLimit: TimeInterval

    /// A test listener is in the test's own process, which has no worker to end.
    private var isService: Bool { if case .service = target { true } else { false } }

    /// The embedded worker, with the peer requirement from this app's own signature.
    public init(requirement: PeerRequirementSpec) {
        target = .service(WorkerPeerPolicy.workerServiceName, requirement)
        let grants = WorkerPeerPolicy.requirement(own: .current(), peer: WorkerPeerPolicy.grantsIdentifier)
        access = WorkerAccessProvider(readGrants: ReadGrantsClient(target: .service(grants)))
        idleLimit = Self.idleLimit
    }

    /// A listener's endpoint (tests: an anonymous listener in the test process).
    public init(endpoint: XPCEndpoint) { self.init(endpoint: endpoint, access: nil) }

    init(endpoint: XPCEndpoint, access: WorkerAccessProvider?, idleLimit: TimeInterval = Self.idleLimit) {
        target = .endpoint(endpoint)
        self.access = access
        self.idleLimit = idleLimit
    }

    public func open(onEvent: @escaping @Sendable (WorkerEvent) -> Void, onClosed: @escaping @Sendable () -> Void)
        throws(JobError) -> any WorkerChannel
    {
        let queue = DispatchQueue(label: "app.zivlet.Zivlet.worker-session")
        let channel = XPCChannel(access: access, isOwnProcess: isService, idleLimit: idleLimit)
        let incoming: @Sendable (XPCReceivedMessage) -> (any Encodable)? = { message in
            if let event = try? message.decode(as: Envelope<WorkerEvent>.self) { onEvent(event.body) }
            return nil
        }
        let cancelled: @Sendable (XPCRichError) -> Void = { error in
            Self.logger.notice("Worker session ended: \(String(describing: error), privacy: .private)")
            channel.markClosed()
            onClosed()
        }
        do {
            let session: XPCSession
            switch target {
            case .service(let name, let requirement):
                session = try XPCSession(
                    xpcService: name, targetQueue: queue, requirement: requirement.xpcRequirement,
                    incomingMessageHandler: incoming, cancellationHandler: cancelled)
            case .endpoint(let endpoint):
                session = try XPCSession(
                    endpoint: endpoint, targetQueue: queue, incomingMessageHandler: incoming,
                    cancellationHandler: cancelled)
            }
            channel.attach(session)
        } catch {
            Self.logger.error("Worker session not opened: \(String(describing: error), privacy: .private)")
            throw .engineMissing(.worker)
        }
        return channel
    }
}
