import Darwin
import EngineTestSupport
import Foundation
import Testing
import ZivletCore

@testable import ZivletIPC
@testable import ZivletWorkerCore

@Suite("The access a request brings, in the worker")
struct AccessScopeTests {
    private static let none = FileGrant(bookmark: Data("x".utf8), volume: "/")

    @Test func aGrantThatIsNoneIsRefused() throws {
        #expect(throws: JobError.workerAccessDenied) { try AccessScope.open(WorkerAccess(reads: [Self.none])) }
    }

    @Test func aRequestWithoutItsAccessNeverReachesAnEngine() async throws {
        let engine = ScriptedEngine()
        let client = try RawClient(service: WorkerService(engines: [engine], onIdle: {}))
        let call = WorkerCall(.ping, access: WorkerAccess(reads: [Self.none]))
        #expect(try await client.send(Envelope(call)) == .failed(.workerAccessDenied))
    }

    @Test func aWorkerWithoutItsSandboxAnswersNothing() async throws {
        let client = try RawClient(
            service: WorkerService(engines: [ScriptedEngine()], onIdle: {}), isConfined: false)
        for request in [WorkerRequest.ping, .capabilities, .inspectPDFs([URL(filePath: "/private/tmp/a.pdf")])] {
            #expect(try await client.send(Envelope(WorkerCall(request))) == .failed(.engineDamaged(.worker)))
        }
    }

    @Test func thisTestProcessIsNotTakenForASandboxedOne() {
        #expect(!ProcessConfinement.isSandboxed)
        #expect(ProcessConfinement.realHome.hasPrefix("/"))
    }
}
