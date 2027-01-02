import Foundation
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import ZivletIPC

@Suite("The worker's boundary for a new archive")
struct CreateArchiveValidatorTests {
    private let rig: ValidatorRig
    private let validator = WorkerRequestValidator(hostedEngines: [.archive])
    private let newPassword = WireSecrets(JobSecrets(newUser: JobSecret(utf8: "abc")))

    init() throws { rig = try ValidatorRig() }

    private func refusal(
        _ members: [URL], job: JobID? = nil, staged: URL? = nil, limit: Int64? = nil, secrets: WireSecrets? = nil,
        by other: WorkerRequestValidator? = nil
    ) -> JobError? {
        let workspace = JobWorkspace(job: rig.job, stagedFile: staged ?? rig.staged)
        let request = WorkerRequest.createArchive(
            ArchiveCreateJob(id: job ?? rig.job, members: members), workspace, outputByteLimit: limit,
            secrets: secrets ?? newPassword)
        do throws(JobError) {
            try (other ?? validator).validate(request)
            return nil
        } catch {
            return error
        }
    }

    @Test func filesAndFoldersPassAndLinksDoNot() throws {
        let folder = rig.dir.url.appending(path: "folder.png")
        #expect(refusal([rig.input, folder]) == nil)
        for name in ["hosts.png", "gone"] {
            #expect(refusal([rig.input, rig.dir.url.appending(path: name)]) == .unsupportedInput(.notAFile), "\(name)")
        }
        #expect(refusal([try #require(URL(string: "file:///tmp/../etc/hosts"))]) == .unsupportedInput(.notAFile))
        #expect(refusal([URL(fileURLWithPath: "/dev/null")]) == .unsupportedInput(.notAFile))
    }

    @Test func itsCountItsPlaceAndItsLimitAreChecked() {
        let most = ArchiveCreateJob.memberCounts.upperBound
        #expect(refusal(Array(repeating: rig.input, count: most)) == nil)
        for count in [0, most + 1] {
            #expect(
                refusal(Array(repeating: rig.input, count: count)) == WorkerRequestValidator.badMemberCount, "\(count)")
        }
        #expect(refusal([rig.input], job: JobID()) != nil)
        #expect(refusal([rig.input], staged: rig.dir.url.appending(path: "out.zip")) == .invalidDestination)
        #expect(refusal([rig.input], limit: 0) != nil && refusal([rig.input], limit: 1) == nil)
        let images = WorkerRequestValidator(hostedEngines: [.image])
        #expect(refusal([rig.input], by: images) == .engineMissing(.archive))
    }

    @Test(arguments: [
        ([WireSecrets.Role.newUser], true), ([.input], false), ([.owner], false), ([.input, .newUser], false),
    ])
    func itTakesTheNewPasswordOnly(roles: [WireSecrets.Role], accepted: Bool) throws {
        let wire = try #require(WireSecrets(entries: roles.map { .init($0, JobSecret(utf8: "abc")) }))
        #expect(refusal([rig.input], secrets: wire) == (accepted ? nil : WorkerRequestValidator.misplacedSecrets))
    }
}
