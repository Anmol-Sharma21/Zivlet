import Darwin
import EngineTestSupport
import Foundation
import Synchronization
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit
import ZivletGrantsCore
import ZivletIPC
import ZivletWorkerCore

@testable import ZivletRuntime

/// A grants helper that answers as told and keeps what it was asked.
final class FakeReadGrants: ReadGranting {
    enum Answer { case real, none, tooFew }

    let asked = Mutex<[[String]]>([])
    private let answer: Answer

    init(_ answer: Answer = .real) { self.answer = answer }

    func grants(for paths: [String]) async throws(JobError) -> [FileGrant?] {
        asked.withLock { $0.append(paths) }
        return switch answer {
        case .real: ReadGranter().grants(for: ReadGrantRequest(paths: paths))
        case .none: paths.map { _ in nil }
        case .tooFew: []
        }
    }
}

@Suite("The access that goes with a request")
struct WorkerAccessProviderTests {
    private func job(in box: Sandbox) throws -> (WorkerRequest, JobWorkspace) {
        try box.file("a.png")
        let request = try box.request("a.png", .png, to: .jpg)
        let workspace = try Publisher().claimStaging(for: request)
        return (.prepare(request, workspace), workspace)
    }

    private func path(of grant: FileGrant) throws -> String {
        try grant.resolved().resolvingSymlinksInPath().path
    }

    @Test func aJobGetsItsInputToReadAndItsFolderToWrite() async throws {
        let box = try Sandbox()
        let (request, workspace) = try job(in: box)
        let access = try await WorkerAccessProvider(readGrants: FakeReadGrants()).call(for: request).access
        #expect(try access.reads.map(path) == [box.dir.appending(path: "a.png").resolvingSymlinksInPath().path])
        let staging = workspace.stagedFile.deletingLastPathComponent().resolvingSymlinksInPath().path
        #expect(try access.writes.map(path) == [staging])
        #expect(access.temporaryFolder == nil)
    }

    @Test func aFileTheAppCanReadButTheWorkerWouldNotFailsTheRequest() async throws {
        let (request, _) = try job(in: try Sandbox())
        for answer in [FakeReadGrants.Answer.none, .tooFew] {
            let provider = WorkerAccessProvider(readGrants: FakeReadGrants(answer))
            await #expect(throws: JobError.workerAccessDenied) { try await provider.call(for: request) }
        }
    }

    @Test func aMissingFileIsLeftForTheWorkerToReport() async throws {
        let box = try Sandbox()
        let (there, gone) = (try box.file("a.pdf"), box.dir.appending(path: "gone.pdf"))
        let call = try await WorkerAccessProvider(readGrants: FakeReadGrants()).call(for: .inspectPDFs([gone, there]))
        #expect(call.access.reads.count == 1 && call.request == .inspectPDFs([gone, there]))
    }

    @Test func aFileNamedTwiceIsGrantedOnceAndAPingAsksForNothing() async throws {
        let box = try Sandbox()
        let file = try box.file("a.pdf")
        let grants = FakeReadGrants()
        let provider = WorkerAccessProvider(readGrants: grants)
        _ = try await provider.call(for: .inspectPDFs([file, file]))
        #expect(try await provider.call(for: .ping) == WorkerCall(.ping))
        #expect(grants.asked.withLock { $0 } == [[file.path]])
    }

    @Test func aStagingFolderThatIsGoneFailsTheRequest() async throws {
        let (request, workspace) = try job(in: try Sandbox())
        try FileManager.default.removeItem(at: workspace.stagedFile.deletingLastPathComponent())
        let provider = WorkerAccessProvider(readGrants: FakeReadGrants())
        await #expect(throws: JobError.workerAccessDenied) { try await provider.call(for: request) }
    }

    @Test func theTransportSendsTheAccessAndRefusesAForeignPlan() async throws {
        let box = try Sandbox()
        let (request, workspace) = try job(in: box)
        guard case .prepare(let job, _, _) = request else { return }
        let listener = WorkerXPCHost.anonymous(service: .scripted())
        defer { listener.cancel() }
        let connection = WorkerConnection(
            transport: XPCSessionFactory(
                endpoint: listener.endpoint, access: WorkerAccessProvider(readGrants: FakeReadGrants())))
        defer { connection.close() }
        let plan = try await connection.prepare(job, workspace: workspace)
        _ = try await connection.execute(plan, job: job.id, context: .init())
        let (_, foreign) = try StagingRig().plan()
        #expect(
            await outcome { () throws(JobError) in
                try await connection.execute(foreign, job: JobID(), context: .init())
            } == .failure(WorkerAccessLedger.foreignFiles))
    }
}

@Suite("The app's side of the grants helper")
struct ReadGrantsClientTests {
    @Test func itsGrantsComeInTheOrderAsked() async throws {
        let box = try Sandbox()
        let file = try box.file("a.png")
        let listener = GrantsXPCHost.anonymous(isConfined: true)
        defer { listener.cancel() }
        let client = ReadGrantsClient(target: .endpoint(listener.endpoint))
        let grants = try await client.grants(for: [box.dir.appending(path: "gone").path, file.path])
        #expect(grants.count == 2 && grants.first == .some(nil) && grants.last != .some(nil))
    }

    @Test func aHelperWithoutItsSandboxGivesNone() async throws {
        let box = try Sandbox()
        let file = try box.file("a.png")
        let listener = GrantsXPCHost.anonymous(isConfined: false)
        defer { listener.cancel() }
        #expect(try await ReadGrantsClient(target: .endpoint(listener.endpoint)).grants(for: [file.path]).isEmpty)
    }

    @Test func aHelperThatIsNotThereIsAnError() async throws {
        let listener = GrantsXPCHost.anonymous(isConfined: true)
        let endpoint = listener.endpoint
        listener.cancel()
        await #expect(throws: JobError.workerAccessDenied) {
            try await ReadGrantsClient(target: .endpoint(endpoint)).grants(for: ["/private/tmp"])
        }
    }
}
