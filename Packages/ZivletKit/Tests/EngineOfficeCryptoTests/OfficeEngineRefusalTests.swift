import Foundation
import OfficeTestSupport
import Synchronization
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import EngineOfficeCrypto

@Suite("Office engine refusals")
struct OfficeEngineRefusalTests {
    private let rig: OfficeRig
    private let package = OOXMLFixtures.docx.package(.small)

    init() throws { rig = try OfficeRig() }

    private func expectRefusal(_ source: URL, _ modes: [ProtectSpec.Mode], _ error: JobError) async throws {
        for mode in modes {
            await #expect(throws: error, "\(mode)") { try await rig.plan(source, mode) }
        }
        try rig.expectNothingWritten()
    }

    private static let everyMode: [ProtectSpec.Mode] = [.lock(nil), .unlock, .changePassword]

    @Test func theAppsLimitsAreTheEngines() {
        #expect(OfficeFileLimits.packageBytes == Int64(OfficeLimits.packageBytes))
        #expect(OfficeFileLimits.containerBytes == Int64(OfficeLimits.containerBytes))
    }

    @Test func aLockedFileIsNotLockedTwice() async throws {
        let agile = try TestContainer.locked(package, randomPassword(), in: rig.dir)
        try await expectRefusal(agile, [.lock(nil)], .alreadyEncrypted)
        let standard = try TestContainer.standard(package, randomPassword(), in: rig.dir)
        try await expectRefusal(standard, [.lock(nil)], .alreadyEncrypted)
    }

    @Test func anOpenFileHasNothingToUnlock() async throws {
        try await expectRefusal(rig.source(package), [.unlock, .changePassword], .unsupportedInput(.notLocked))
    }

    /// Restrictions are for PDFs; dropping them silently would lock a file less than was asked.
    @Test func restrictionsAreRefused() async throws {
        let restrictions = PDFRestrictions(printing: .none, copying: false, editing: false)
        try await expectRefusal(
            rig.source(package), [.lock(restrictions)], .internalInvariant(OfficeEngine.planMessage))
    }

    @Test func filesThatNoPasswordOpens() async throws {
        let map = DataSpaces.map(of: ["DRMEncryptedDataSpace"])
        let spaces = try DataSpaces.storage(map: map, transform: DataSpaces.transform)
        let irm = try TestContainer.made(info: nil, dataSpaces: spaces, in: rig.dir)
        try await expectRefusal(irm, Self.everyMode, .drmProtected)

        let extensible = try TestContainer.made(info: [4, 0, 3, 0, 0x10, 0, 0, 0], in: rig.dir)
        try await expectRefusal(extensible, Self.everyMode, .unsupportedEncryption)
    }

    @Test func filesThatAreNoOfficeFiles() async throws {
        try await expectRefusal(
            rig.source(Data("not a document".utf8)), Self.everyMode, .unsupportedInput(.contentMismatch))
        try await expectRefusal(
            rig.source(HostileCFB.file(.directoryLoop)), Self.everyMode, .unsupportedInput(.officeDamaged))
        try await expectRefusal(
            rig.dir.url.appending(path: "gone.docx"), Self.everyMode, .unsupportedInput(.unreadable))
    }

    @Test func aFileOverTheLimit() async throws {
        let url = try rig.source(Data([0x50, 0x4B, 3, 4]))
        let handle = try FileHandle(forWritingTo: url)
        try handle.seek(toOffset: UInt64(OfficeLimits.packageBytes))
        try handle.write(contentsOf: Data([0]))
        try handle.close()
        try await expectRefusal(url, Self.everyMode, .unsupportedInput(.officeTooLarge))
    }

    private func execute(_ plan: ExecutionPlan, _ secrets: JobSecrets?, limit: Int64? = nil) async throws {
        _ = try await rig.engine.execute(
            plan, context: ExecutionContext(outputByteLimit: limit), secrets: secrets)
    }

    /// The file the plan was made for is replaced before the job runs.
    @Test func theCopyIsLookedAtAgain() async throws {
        let source = try rig.source(package)
        let plan = try await rig.plan(source, .lock(nil))
        let locked = try TestContainer.locked(package, randomPassword(), in: rig.dir)
        try Data(contentsOf: locked).write(to: source)
        await #expect(throws: JobError.alreadyEncrypted) {
            try await execute(plan, JobSecrets(newUser: newPassword()))
        }
        try rig.expectNothingWritten()
    }

    @Test func aChangedFileIsNeverWrittenOut() async throws {
        let password = newPassword()
        let secret = try OfficeRun.utf16(password)
        var agile = try Data(contentsOf: TestContainer.locked(package, secret, in: rig.dir))
        agile[20_000] ^= 1
        let standard = try TestContainer.standard(package, secret, in: rig.dir) { $0[20_000] ^= 1 }
        for source in [try rig.source(agile, "Agile.docx"), standard] {
            for mode in [ProtectSpec.Mode.unlock, .changePassword] {
                let plan = try await rig.plan(source, mode)
                await #expect(throws: JobError.integrityFailed, "\(source.lastPathComponent) \(mode)") {
                    try await execute(plan, JobSecrets(input: password, newUser: newPassword()))
                }
            }
        }
        #expect(try rig.stagingFiles() == ["staged.docx"])
    }

    @Test func aMissingPasswordIsSaidSo() async throws {
        let source = try TestContainer.locked(package, randomPassword(), in: rig.dir)
        let plan = try await rig.plan(source, .unlock)
        await #expect(throws: JobError.passwordRequired) { try await execute(plan, nil) }
        let lock = try await rig.plan(rig.source(package, "Open.docx"), .lock(nil))
        await #expect(throws: JobError.internalInvariant(OfficeEngine.passwordMessage)) {
            try await execute(lock, JobSecrets(newUser: JobSecret(utf8: "")))
        }
        try rig.expectNothingWritten()
    }

    @Test func aFullDiskIsNoticedBeforeAnythingIsWritten() async throws {
        let plan = try await rig.plan(rig.source(package), .lock(nil))
        await #expect(throws: JobError.diskFull) {
            try await execute(plan, JobSecrets(newUser: newPassword()), limit: Int64(package.count))
        }
        try rig.expectNothingWritten()
    }

    /// Something else at the staged file's place is never written to.
    @Test func onlyTheClaimedEmptyFileIsWritten() async throws {
        let plan = try await rig.plan(rig.source(package), .lock(nil))
        let other = try rig.dir.file("other.txt", "")
        let secrets = JobSecrets(newUser: newPassword())
        let error = JobError.internalInvariant(OfficeEngine.stagedFileMessage)
        let files = FileManager.default
        try files.removeItem(at: rig.staged)
        await #expect(throws: error, "nothing there") { try await execute(plan, secrets) }
        try files.createSymbolicLink(at: rig.staged, withDestinationURL: other)
        await #expect(throws: error, "a link") { try await execute(plan, secrets) }
        try files.removeItem(at: rig.staged)
        try files.linkItem(at: other, to: rig.staged)
        await #expect(throws: error, "a second name of a file") { try await execute(plan, secrets) }
        try files.removeItem(at: rig.staged)
        try Data("full".utf8).write(to: rig.staged)
        await #expect(throws: error, "a file with content") { try await execute(plan, secrets) }
        #expect(try Data(contentsOf: other).isEmpty)
    }

    /// Cancelled at every stage of a 38 MB lock, by the number of looks at the flag.
    @Test(arguments: [0, 2, 20, 40])
    func aCancelLeavesNoCopy(_ looks: Int) throws {
        let source = try rig.source(OOXMLFixtures.docx.package(.large))
        let run = OfficeRun(
            stage: OfficeStage(source: source, mode: .lock, input: .plain), staged: rig.staged,
            secrets: JobSecrets(newUser: newPassword()), parameters: .product)
        let left = Mutex(looks)
        #expect(throws: JobError.cancelled) {
            try run.write(
                progress: .discard,
                isCancelled: {
                    left.withLock { left in
                        left -= 1
                        return left < 0
                    }
                })
        }
        #expect(try rig.stagingFiles() == ["staged.docx"])
    }

    @Test func aCancelledTaskStopsTheEngine() async throws {
        let plan = try await rig.plan(rig.source(OOXMLFixtures.docx.package(.large)), .lock(nil))
        let (started, signal) = AsyncStream.makeStream(of: Void.self)
        let context = ExecutionContext(progress: ProgressSink(interval: .zero) { _ in signal.yield() })
        let engine = rig.engine
        let task = Task {
            try await engine.execute(plan, context: context, secrets: JobSecrets(newUser: newPassword()))
        }
        for await _ in started { break }
        task.cancel()
        await #expect(throws: JobError.cancelled) { try await task.value }
        #expect(try rig.stagingFiles() == ["staged.docx"])
    }

    @Test func aPlanOfAnotherEngineIsRefused() async throws {
        let stage = PDFStage(source: rig.staged, encryption: .remove, pageCount: 1)
        let plan = try ExecutionPlan(
            engine: .pdf, stages: [.pdf(stage)], stageWeights: [1], lanes: [.cpu], outputFormat: .pdf,
            stagedFile: rig.staged)
        await #expect(throws: JobError.internalInvariant(OfficeEngine.planMessage)) { try await execute(plan, nil) }
    }

    @Test func theProbeReaderSaysWhatAFileIs() async throws {
        let reader = OfficeProbeReader()
        #expect(await reader.inspect(try rig.source(package)) == .success(.plain))
        let agile = try TestContainer.locked(package, randomPassword(), in: rig.dir)
        #expect(await reader.inspect(agile) == .success(.agile))
        let standard = try TestContainer.standard(package, randomPassword(), in: rig.dir)
        #expect(await reader.inspect(standard) == .success(.standard))
        #expect(
            await reader.inspect(rig.dir.url.appending(path: "gone")) == .failure(.unsupportedInput(.unreadable)))
    }
}
