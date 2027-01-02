import Foundation
import Testing
@preconcurrency import XPC

@testable import ZivletIPC

/// The worker's rule for its callers, put to the system itself: a session inside this process requires it of its peer,
/// which is this process, so the identifier that must match is this one's own.
@Suite("The caller requirement as macOS applies it")
struct CallerRequirementTests {
    private func accepts(_ spec: PeerRequirementSpec) async throws -> Bool {
        let listener = XPCListener { request in
            request.accept { (message: XPCReceivedMessage) -> (any Encodable)? in "pong" }
        }
        defer { listener.cancel() }
        let session = try XPCSession(endpoint: listener.endpoint, options: .inactive)
        session.setPeerRequirement(spec.xpcRequirement)
        try session.activate()
        defer { session.cancel(reason: "test done") }
        return await withCheckedContinuation { continuation in
            do {
                try session.send("ping") { (result: Result<XPCReceivedMessage, XPCRichError>) in
                    continuation.resume(returning: (try? result.get()) != nil)
                }
            } catch {
                continuation.resume(returning: false)
            }
        }
    }

    private func own() throws -> String { try #require(SigningIdentity.current().identifier) }

    @Test func oneOfTheIdentifiersIsEnoughInEitherPlace() async throws {
        let own = try own()
        #expect(try await accepts(.caller(team: nil, identifiers: [own, "app.zivlet.Other"])))
        #expect(try await accepts(.caller(team: nil, identifiers: ["app.zivlet.Other", own])))
    }

    @Test func anyOtherIdentifierIsRefused() async throws {
        let own = try own()
        #expect(try await !accepts(.caller(team: nil, identifiers: ["app.zivlet.Other", own + ".x"])))
        #expect(try await !accepts(.caller(team: nil, identifiers: [String(own.dropLast())])))
    }

    @Test func theRightIdentifierWithoutTheTeamIsRefused() async throws {
        #expect(try await !accepts(.caller(team: "ABCDE12345", identifiers: [own()])))
    }
}
