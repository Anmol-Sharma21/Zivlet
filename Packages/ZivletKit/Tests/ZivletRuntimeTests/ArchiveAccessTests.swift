import Foundation
import Testing
import ZivletCore
import ZivletEngineKit
import ZivletIPC

@testable import ZivletRuntime

/// The same rules for archives: a set's volumes, files and whole folders to lock, and a new archive's one request.
@Suite("What an archive job gives the worker")
struct ArchiveAccessTests {
    private static let secret = URL(filePath: "/private/tmp/zl/home/secret.part2.rar")
    private static let parts = (1...3).map { URL(filePath: "/private/tmp/zl/in/Set.part\($0).rar") }

    private func staged(_ job: JobID, _ name: String = "staged.zip") -> URL {
        URL(filePath: "/private/tmp/zl/out/.zivlet-\(job)/\(name)")
    }

    private func output(_ url: URL) -> StagedOutput { StagedOutput(format: .zip, url: url, byteCount: 1) }

    private func plan(_ job: JobID, volumes: [URL]) throws -> ExecutionPlan {
        let work = ArchiveStage.Work.extract(published: URL(filePath: "/private/tmp/zl/out/Set Extracted"))
        return try ExecutionPlan(
            engine: .archive,
            stages: [.archive(ArchiveStage(source: Self.parts[0], sourceFormat: .rar, work: work, volumes: volumes))],
            stageWeights: [1], lanes: [.cpu], outputFormat: .rar, stagedFile: staged(job, "staged.rar"))
    }

    @Test func aSetsVolumesAreItsInputsAndNoOtherFileIs() throws {
        let items = try Self.parts.map { try InputItem(url: $0, format: .rar, byteCount: 1) }
        let request = try JobRequest(
            input: items[0], operation: .extract(ExtractSpec(volumes: Array(items.dropFirst()))),
            destination: URL(filePath: "/private/tmp/zl/out"))
        let prepare = WorkerRequest.prepare(
            request, JobWorkspace(job: request.id, stagedFile: staged(request.id, "staged.rar")))
        let ledger = WorkerAccessLedger()
        #expect(try ledger.access(for: prepare).reads == Self.parts)
        let good = try plan(request.id, volumes: Array(Self.parts.dropFirst()))
        try ledger.check(.planned(good), to: prepare)
        #expect(
            try ledger.access(for: .execute(request.id, good, outputByteLimit: nil))
                == RequestAccess(reads: Self.parts, stagedFile: good.stagedFile))
        #expect(throws: WorkerAccessLedger.foreignFiles) {
            try ledger.check(.planned(plan(request.id, volumes: [Self.secret])), to: prepare)
        }
    }

    @Test func aNewArchiveGetsItsMembersAndItsFolder() throws {
        let job = JobID()
        let members = [URL(filePath: "/private/tmp/zl/in/a.txt"), URL(filePath: "/private/tmp/zl/in/Folder")]
        let request = WorkerRequest.createArchive(
            ArchiveCreateJob(id: job, members: members), JobWorkspace(job: job, stagedFile: staged(job)),
            outputByteLimit: nil)
        let ledger = WorkerAccessLedger()
        #expect(try ledger.access(for: request) == RequestAccess(reads: members, stagedFile: staged(job)))
        try ledger.check(.staged(output(staged(job))), to: request)
        for other in [staged(JobID()), staged(job, "other.zip"), Self.secret] {
            #expect(throws: WorkerAccessLedger.foreignFiles) { try ledger.check(.staged(output(other)), to: request) }
        }
    }

    @Test func archivesAreLookedAtOneByOne() throws {
        #expect(
            try WorkerAccessLedger().access(for: .inspectArchives(Self.parts)) == RequestAccess(reads: Self.parts))
    }

    /// An answer that names files to a question that has none.
    @Test func anOutputNobodyAskedForIsRefused() throws {
        let job = JobID()
        #expect(throws: WorkerAccessLedger.foreignFiles) {
            try WorkerAccessLedger().check(.staged(output(staged(job))), to: .inspectArchives(Self.parts))
        }
        #expect(throws: WorkerAccessLedger.foreignFiles) {
            try WorkerAccessLedger().check(.planned(plan(job, volumes: [])), to: .ping)
        }
    }
}
