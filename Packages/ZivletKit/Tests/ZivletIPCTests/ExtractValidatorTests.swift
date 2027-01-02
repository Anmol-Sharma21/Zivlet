import Foundation
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import ZivletIPC

@Suite("The worker's boundary for an extraction")
struct ExtractValidatorTests {
    private let rig: ValidatorRig
    private let validator = WorkerRequestValidator(hostedEngines: [.archive])

    init() throws { rig = try ValidatorRig() }

    private func refusal(_ request: WorkerRequest) -> JobError? {
        do throws(JobError) {
            try validator.validate(request)
            return nil
        } catch {
            return error
        }
    }

    private func plan(volumes: [URL] = [], format: FormatID = .zip) throws -> ExecutionPlan {
        let stage = ArchiveStage(
            source: rig.input, sourceFormat: format, work: .extract(published: rig.dir.url), volumes: volumes)
        return try ExecutionPlan(
            engine: .archive, stages: [.archive(stage)], stageWeights: [1], lanes: [.cpu], outputFormat: format,
            stagedFile: rig.staged)
    }

    private func execute(_ plan: ExecutionPlan, _ secrets: WireSecrets? = nil) -> WorkerRequest {
        .execute(rig.job, plan, outputByteLimit: nil, secrets: secrets)
    }

    @Test func everyPartOfASetIsChecked() throws {
        #expect(refusal(execute(try plan(volumes: [rig.input]))) == nil)
        for name in ["hosts.png", "gone", "folder.png"] {
            let volumes = [rig.input, rig.dir.url.appending(path: name)]
            #expect(refusal(execute(try plan(volumes: volumes))) != nil, "\(name)")
        }
        let most = ExtractSpec.maxVolumes
        #expect(refusal(execute(try plan(volumes: Array(repeating: rig.input, count: most - 1)))) == nil)
        #expect(
            refusal(execute(try plan(volumes: Array(repeating: rig.input, count: most))))
                == .unsupportedInput(.tooLarge))
    }

    @Test(arguments: [([WireSecrets.Role.input], true), ([.newUser], false), ([.input, .newUser], false)])
    func itOnlyOpens(roles: [WireSecrets.Role], accepted: Bool) throws {
        let wire = try #require(WireSecrets(entries: roles.map { .init($0, JobSecret(utf8: "abc")) }))
        let zip = try rig.dir.file("input.zip", "some bytes")
        guard case .prepare(let base, let workspace, _) = try rig.prepare() else {
            Issue.record("not a prepare")
            return
        }
        let job = try JobRequest(
            id: base.id, input: try InputItem(url: zip, format: .zip, byteCount: 10),
            operation: .extract(ExtractSpec()),
            destination: base.destination)
        let plan = try plan()
        let output = StagedOutput(format: .zip, url: rig.staged, byteCount: 3)
        for request in [
            WorkerRequest.prepare(job, workspace, secrets: wire), execute(plan, wire),
            .verify(output, plan, secrets: wire),
        ] {
            #expect(refusal(request) == (accepted ? nil : WorkerRequestValidator.misplacedSecrets))
        }
    }

    /// Only a ZIP opens with a password here.
    @Test func otherArchivesTakeNone() throws {
        let wire = try #require(WireSecrets(JobSecrets(input: JobSecret(utf8: "abc"))))
        let rar = try rig.dir.file("input.rar", "some bytes")
        guard case .prepare(let base, let workspace, _) = try rig.prepare() else {
            Issue.record("not a prepare")
            return
        }
        let job = try JobRequest(
            id: base.id, input: try InputItem(url: rar, format: .rar, byteCount: 10),
            operation: .extract(ExtractSpec()),
            destination: base.destination)
        #expect(
            refusal(.prepare(job, workspace, secrets: wire)) == WorkerRequestValidator.misplacedSecrets)
        #expect(refusal(.prepare(job, workspace, secrets: nil)) == nil)
    }
}
