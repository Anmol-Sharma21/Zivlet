import EngineOfficeCrypto
import EngineTestSupport
import Foundation
import OfficeTestSupport
import TestSupport
import Testing
import WorkerTestSupport
import ZivletCore
import ZivletEngineKit
import ZivletIPC
import ZivletRuntime

@testable import ZivletWorkerCore

/// The real Office engine behind the loopback worker and the app's scheduler.
struct OfficeWorkerRig {
    let dir: TempDir
    let scheduler: JobScheduler
    let connection: WorkerConnection

    init() async throws {
        dir = try TempDir(prefix: "zivlet-office-worker")
        let service = WorkerService(engines: [OfficeEngine()], office: OfficeProbeReader(), onIdle: {})
        connection = WorkerConnection(transport: LoopbackTransport(service: service))
        let capability = try #require(try await connection.capabilities().engine(.office))
        scheduler = JobScheduler(
            engines: [RemoteEngine(capability: capability, connection: connection)],
            lanes: .standard(performanceCores: 4), records: nil, processes: SystemProcesses(), clock: { .zero })
    }

    func source(_ bytes: Data, _ name: String = "Report.docx") throws -> URL {
        let url = dir.url.appending(path: name)
        try bytes.write(to: url)
        return url
    }

    func request(_ source: URL, _ mode: ProtectSpec.Mode) throws -> JobRequest {
        let item = try InputItem(url: source, format: .docx, byteCount: 1)
        return try JobRequest(input: item, operation: .protect(ProtectSpec(mode: mode)), destination: dir.url)
    }

    /// Runs one job and returns its last state.
    func run(_ request: JobRequest, _ secrets: JobSecrets) async -> JobState {
        let batch = await scheduler.submit(
            [request], secrets: BatchSecrets.shared(secrets, for: [request.id]))
        var last = JobState.queued
        for await event in scheduler.events {
            if case .changed(batch, _, let state) = event { last = state }
            if case .finished(batch) = event { break }
        }
        await scheduler.waitUntilIdle()
        return last
    }

    func stagingFolders() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir.url.path)
            .filter { $0.hasPrefix(JobWorkspace.stagingFolderPrefix) }
    }
}

@Suite("Office files in the worker")
struct OfficeWorkerTests {
    private let package = OOXMLFixtures.docx.package(.small)

    @Test func theWorkerOffersTheThreePairs() async throws {
        let rig = try await OfficeWorkerRig()
        let capability = try #require(try await rig.connection.capabilities().engine(.office))
        #expect(Set(capability.routes.map(\.pair)) == ConversionPair.protectOffice)
        #expect(capability.routes.allSatisfy { $0.availability.isAvailable })
    }

    @Test func aFileIsLockedAndUnlockedThroughTheScheduler() async throws {
        let rig = try await OfficeWorkerRig()
        let secret = JobSecret(utf8: UUID().uuidString)
        let text = secret.withBytes { String(bytes: $0, encoding: .utf8) }
        let source = try rig.source(package)
        let locked = try #require(
            await rig.run(try rig.request(source, .lock(nil)), JobSecrets(newUser: secret)).publishedURL)
        #expect(locked.lastPathComponent == "Report Locked.docx" && secret.isWiped)
        let again = JobSecret(utf8: try #require(text))
        let unlocked = try #require(
            await rig.run(try rig.request(locked, .unlock), JobSecrets(input: again)).publishedURL)
        #expect(unlocked.lastPathComponent == "Report Unlocked.docx")
        #expect(try Data(contentsOf: unlocked) == package)
        #expect(try Data(contentsOf: source) == package)
        #expect(try rig.stagingFolders().isEmpty)
    }

    @Test func eachInspectedFileGetsItsOwnAnswerInOrder() async throws {
        let rig = try await OfficeWorkerRig()
        let plain = try rig.source(package)
        let secrets = JobSecrets(newUser: JobSecret(utf8: UUID().uuidString))
        let locked = try #require(await rig.run(try rig.request(plain, .lock(nil)), secrets).publishedURL)
        let irm = try rig.source(HostileCFB.rightsManagedFile(), "Managed.docx")
        let damaged = try rig.source(HostileCFB.file(.directoryLoop), "Damaged.docx")
        let answers = try await rig.connection.inspectOffice([irm, plain, damaged, locked])
        #expect(
            answers == [
                .refused(.drmProtected), .read(.plain), .refused(.unsupportedInput(.officeDamaged)), .read(.agile),
            ])
    }

    @Test func aWorkerWithoutAReaderSaysTheEngineIsMissing() async throws {
        let dir = try TempDir()
        let request = WorkerRequest.inspectOffice([try dir.file("a.docx", "PK")])
        let service = WorkerService(engines: [], onIdle: {})
        #expect(await service.handle(request, events: { _ in }) == .failed(.engineMissing(.office)))
    }
}
