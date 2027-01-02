import Foundation
@preconcurrency import XPC
import ZivletIPC
import os

/// The helper's XPC side. It answers only the app and the command-line tool, and only when `isConfined`: without its
/// sandbox its grants would allow writing.
public enum GrantsXPCHost {
    private static let logger = Logger(subsystem: "app.zivlet.Zivlet", category: "scheduler")

    public static func listen(isConfined: Bool, requirement: PeerRequirementSpec) throws -> XPCListener {
        try XPCListener(service: WorkerPeerPolicy.grantsIdentifier, requirement: requirement.xpcRequirement) {
            request in accept(request, isConfined: isConfined)
        }
    }

    /// An anonymous listener in this process, for tests.
    public static func anonymous(isConfined: Bool) -> XPCListener {
        XPCListener { request in accept(request, isConfined: isConfined) }
    }

    private static func accept(_ request: XPCListener.IncomingSessionRequest, isConfined: Bool)
        -> XPCListener.IncomingSessionRequest.Decision
    {
        request.accept { (message: XPCReceivedMessage) -> (any Encodable)? in
            guard isConfined, let asked = try? message.decode(as: Envelope<ReadGrantRequest>.self) else {
                logger.error("A question for grants was refused")
                return Envelope(ReadGrantReply(grants: []))
            }
            return Envelope(ReadGrantReply(grants: ReadGranter().grants(for: asked.body)))
        }
    }
}
