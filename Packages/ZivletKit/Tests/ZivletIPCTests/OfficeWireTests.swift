import Foundation
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit
import ZivletIPC

/// The worker's boundary for Office files: the same checks as for PDFs, by the Office engine's own name.
@Suite("Office files on the worker's wire")
struct OfficeWireTests {
    private let rig: ValidatorRig
    private let validator = WorkerRequestValidator(hostedEngines: [.office])
    private let source: URL

    init() throws {
        rig = try ValidatorRig()
        source = try rig.dir.file("Report.docx", "PK\u{3}\u{4}")
    }

    private func plan(source: URL) throws -> ExecutionPlan {
        try ExecutionPlan(
            engine: .office, stages: [.office(OfficeStage(source: source, mode: .lock, input: .plain))],
            stageWeights: [1], lanes: [.cpu], outputFormat: .docx,
            stagedFile: rig.staged.deletingLastPathComponent().appending(path: "staged.docx"))
    }

    private func expectRefusal(_ request: WorkerRequest, _ error: JobError) {
        #expect(throws: error) { try validator.validate(request) }
    }

    @Test func thisAddsNoProtocolVersion() { #expect(WorkerProtocol.version == 8) }

    @Test func anInspectionNeedsTheEngineSafeFilesAndACount() throws {
        try validator.validate(.inspectOffice([source]))
        try validator.validate(
            .inspectOffice(Array(repeating: source, count: WorkerRequestValidator.maximumInspections)))
        #expect(throws: JobError.engineMissing(.office)) {
            try WorkerRequestValidator(hostedEngines: [.pdf, .image]).validate(.inspectOffice([source]))
        }
        expectRefusal(.inspectOffice([]), WorkerRequestValidator.tooManyInspections)
        let many = Array(repeating: source, count: WorkerRequestValidator.maximumInspections + 1)
        expectRefusal(.inspectOffice(many), WorkerRequestValidator.tooManyInspections)
        expectRefusal(.inspectOffice([source, rig.dir.url]), .unsupportedInput(.notAFile))
    }

    @Test func aStageNeedsARegularFileWithinTheLimit() throws {
        try validator.validate(.execute(rig.job, plan(source: source), outputByteLimit: nil))
        let link = rig.dir.url.appending(path: "link.docx")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        expectRefusal(
            .execute(rig.job, try plan(source: link), outputByteLimit: nil), .unsupportedInput(.notAFile))
        let large = try rig.dir.file("Large.docx", "PK")
        let handle = try FileHandle(forWritingTo: large)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(OfficeFileLimits.containerBytes))
        try handle.write(contentsOf: Data([0]))
        let tooLarge = JobError.unsupportedInput(.officeTooLarge)
        expectRefusal(.execute(rig.job, try plan(source: large), outputByteLimit: nil), tooLarge)
        let item = try InputItem(url: large, format: .docx, byteCount: 1)
        let job = try JobRequest(
            id: rig.job, input: item, operation: .protect(ProtectSpec(mode: .unlock)), destination: rig.dir.url)
        expectRefusal(.prepare(job, JobWorkspace(job: rig.job, stagedFile: rig.staged)), tooLarge)
    }

    /// Verify reads the job's private copy, so the user may move or change the original meanwhile.
    @Test func verifyNeedsTheCopyAndNotTheOriginal() throws {
        let plan = try plan(source: source)
        let output = StagedOutput(format: .docx, url: plan.stagedFile, byteCount: 1)
        try FileManager.default.removeItem(at: source)
        #expect(throws: JobError.self, "no copy") { try validator.validate(.verify(output, plan)) }
        let copy = StagedFile.temporary(beside: plan.stagedFile, suffix: "input")
        try Data("PK".utf8).write(to: copy)
        try validator.validate(.verify(output, plan))
        expectRefusal(.execute(rig.job, plan, outputByteLimit: nil), .unsupportedInput(.notAFile))
        try FileManager.default.removeItem(at: copy)
        try FileManager.default.createSymbolicLink(at: copy, withDestinationURL: rig.dir.url)
        #expect(throws: JobError.self, "a link") { try validator.validate(.verify(output, plan)) }
    }

    @Test func onlyItsOwnStepsCarryPasswords() throws {
        let wire = WireSecrets(JobSecrets(newUser: JobSecret(utf8: UUID().uuidString)))
        let plan = try plan(source: source)
        let output = StagedOutput(format: .docx, url: plan.stagedFile, byteCount: 1)
        try Data("PK".utf8).write(to: StagedFile.temporary(beside: plan.stagedFile, suffix: "input"))
        try validator.validate(.execute(rig.job, plan, outputByteLimit: nil, secrets: wire))
        try validator.validate(.verify(output, plan, secrets: wire))
        expectRefusal(
            .execute(rig.job, try rig.plan(), outputByteLimit: nil, secrets: wire),
            WorkerRequestValidator.misplacedSecrets)
    }
}
