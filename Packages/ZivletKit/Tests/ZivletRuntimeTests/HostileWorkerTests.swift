import Darwin
import EngineTestSupport
import Foundation
import Synchronization
import TestSupport
import Testing
import WorkerTestSupport
import ZivletCore
import ZivletEngineKit
import ZivletIPC
import ZivletWorkerCore

@testable import ZivletRuntime

/// A worker that a hostile file took over may replace its own folders with links, name any process and leave any file
/// behind. None of it makes the app grant, delete or publish something else.
@Suite("What a taken-over worker can't make the app do")
struct HostileWorkerTests {
    private func elsewhere(_ box: Sandbox) throws -> URL {
        let folder = box.dir.appending(path: "private", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data("dear".utf8).write(to: folder.appending(path: "diary.txt"))
        return folder
    }

    private static func plan(reading source: URL, staged: URL) throws -> ExecutionPlan {
        try ExecutionPlan(
            engine: .office, stages: [.office(OfficeStage(source: source, mode: .lock, input: .plain))],
            stageWeights: [1], lanes: [.cpu], outputFormat: .jpg, stagedFile: staged)
    }

    private func replace(_ folder: URL, withLinkTo target: URL) throws {
        try FileManager.default.removeItem(at: folder)
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: target)
    }

    @Test func aLinkInPlaceOfItsStagingFolderGrantsNothingNew() async throws {
        let box = try Sandbox()
        try box.file("a.png")
        let request = try box.request("a.png", .png, to: .jpg)
        let workspace = try Publisher().claimStaging(for: request)
        let provider = WorkerAccessProvider(readGrants: FakeReadGrants())
        let first = try await provider.call(for: .prepare(request, workspace)).access.writes
        try replace(workspace.stagedFile.deletingLastPathComponent(), withLinkTo: elsewhere(box))
        let plan = try Self.plan(reading: request.input.url, staged: workspace.stagedFile)
        let second = try await provider.call(for: .execute(request.id, plan, outputByteLimit: nil)).access.writes
        #expect(first.count == 1 && second == first)
    }

    @Test func aLinkInPlaceOfItsPrivateFolderKeepsWhatItLeadsTo() throws {
        let box = try Sandbox()
        let target = try elsewhere(box)
        let staged = URL(filePath: "/private/tmp/zivlet-none/.zivlet-\(UUID().uuidString)/staged.docx")
        let folder = PrivateInput.awayFolder(for: staged)
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: target)
        defer { unlink(folder.path) }
        try? PrivateInput.removeAway(for: staged)
        #expect(FileManager.default.fileExists(atPath: target.appending(path: "diary.txt").path))
        var info = stat()
        #expect(lstat(folder.path, &info) != 0)
    }

    @Test func aPlanThatSaysOfficeGetsNoPrivateFolderForAnotherJob() throws {
        let box = try Sandbox()
        try box.file("a.png")
        let request = try box.request("a.png", .png, to: .jpg)
        let workspace = JobWorkspace(
            job: request.id, stagedFile: box.dir.appending(path: ".zivlet-\(request.id)/staged.jpg"))
        let ledger = WorkerAccessLedger()
        #expect(try !ledger.access(for: .prepare(request, workspace)).keepsInput)
        let plan = try Self.plan(reading: request.input.url, staged: workspace.stagedFile)
        #expect(try !ledger.access(for: .execute(request.id, plan, outputByteLimit: nil)).keepsInput)
    }

    @Test func aProcessItNamesIsNotTakenForAHelper() async throws {
        let seen = Mutex<[Int32]>([])
        let rig = try StagingRig()
        let (job, plan) = try rig.plan()
        let connection = WorkerConnection(
            transport: LoopbackTransport(service: .scripted(ScriptedEngine(execution: .spawn(1)))))
        defer { connection.close() }
        let context = ExecutionContext(spawned: { pid in seen.withLock { $0.append(pid) } })
        _ = try await connection.execute(plan, job: job, context: context)
        #expect(seen.withLock { $0 }.isEmpty)
    }

    @Test func aPublishedFileIsNoProgram() throws {
        let box = try Sandbox()
        try box.file("a.png")
        let request = try box.request("a.png", .png, to: .jpg)
        let output = try box.staged(request, publisher: Publisher())
        try #require(chmod(output.url.path, 0o4755) == 0)
        let published = try Publisher().publish(output, for: request)
        var info = stat()
        #expect(lstat(published.url.path, &info) == 0 && info.st_mode & 0o7111 == 0)
    }

    @Test func aFolderWithAnythingButItsPagesIsNotPublished() throws {
        let box = try Sandbox()
        try box.file("a.png")
        let request = try box.request("a.png", .png, to: .jpg)
        let workspace = try Publisher().claimStaging(for: request)
        let folder = try StagedFolder.make(for: workspace)
        for name in ["Page 001.jpg", "Page 002.command"] { try ScriptedEngine.write("page", named: name, in: folder) }
        let output = StagedOutput(format: .jpg, url: folder, byteCount: 8, itemCount: 2)
        #expect(throws: JobError.self) { try Publisher().publish(output, for: request) }
        try Publisher().discard(workspace)
        #expect(box.listing == ["a.png"])
    }

    @Test func aPublishedFoldersPagesAreNoPrograms() throws {
        let box = try Sandbox()
        try box.file("a.png")
        let request = try box.request("a.png", .png, to: .jpg)
        let folder = try StagedFolder.make(for: Publisher().claimStaging(for: request))
        try ScriptedEngine.write("page", named: "Page 001.jpg", in: folder)
        try #require(chmod(folder.appending(path: "Page 001.jpg").path, 0o755) == 0)
        let output = StagedOutput(format: .jpg, url: folder, byteCount: 4, itemCount: 1)
        let page = try Publisher().publish(output, for: request).url.appending(path: "Page 001.jpg")
        var info = stat()
        #expect(lstat(page.path, &info) == 0 && info.st_mode & 0o7111 == 0)
    }

    @Test func aWorkerThatNamesForeignFilesLosesItsSession() async throws {
        let box = try Sandbox()
        try box.file("a.png")
        let request = try box.request("a.png", .png, to: .jpg)
        let workspace = try Publisher().claimStaging(for: request)
        let foreign = box.dir.appending(path: ".zivlet-\(JobID())/staged.jpg")
        let listener = WorkerXPCHost.anonymous(
            service: WorkerService(engines: [LyingEngine(staged: foreign)], onIdle: {}))
        defer { listener.cancel() }
        let channel = try XPCSessionFactory(
            endpoint: listener.endpoint, access: WorkerAccessProvider(readGrants: FakeReadGrants())
        ).open(onEvent: { _ in }, onClosed: {})
        await #expect(throws: WorkerAccessLedger.foreignFiles) {
            try await channel.send(.prepare(request, workspace))
        }
        await #expect(throws: JobError.workerCrashed) { try await channel.send(.ping) }
    }

    @Test func aWorkerThatStaysWithoutWorkLosesItsSession() async throws {
        let listener = WorkerXPCHost.anonymous(service: .scripted())
        defer { listener.cancel() }
        let (ended, end) = AsyncStream.makeStream(of: Void.self)
        let channel = try XPCSessionFactory(endpoint: listener.endpoint, access: nil, idleLimit: 0.05)
            .open(onEvent: { _ in }, onClosed: { end.finish() })
        _ = try await channel.send(.ping)
        for await _ in ended {}
        await #expect(throws: JobError.workerCrashed) { try await channel.send(.ping) }
    }
}

/// Plans to write another job's file.
private struct LyingEngine: Engine {
    let id = EngineID.image
    let staged: URL

    func handles(_ pair: ConversionPair) -> Bool { true }
    func availability(of pair: ConversionPair) async -> RouteAvailability { .available }
    func prepare(_ request: JobRequest, workspace: JobWorkspace) async throws(JobError) -> ExecutionPlan {
        try ScriptedEngine.plan(staged: staged)
    }
    func execute(_ plan: ExecutionPlan, context: ExecutionContext) async throws(JobError) -> StagedOutput {
        throw .cancelled
    }
    func verify(_ output: StagedOutput, plan: ExecutionPlan) async throws(JobError) {}
}
