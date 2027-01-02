import Foundation
import TestSupport
import Testing
import ZivletActions
import ZivletCore
import ZivletEngineKit
import ZivletRuntime

@testable import ZivletUI

/// Converting a drop with locked files in it: the open ones go at once in one batch; each
/// locked one is asked for and runs as its own job, so a wrong password asks again for that file only.
@Suite("Locked files are asked for before they convert")
@MainActor
struct LockedConversionFlowTests {
    final class Log {
        var plain: [[String]] = []
        var attempts: [String] = []
        var secrets: [JobSecrets] = []
    }

    let log = Log()
    let files = ["a.pdf", "b.pdf", "c.zip"].map { URL(fileURLWithPath: "/in/" + $0) }

    func answer(_ text: String) -> PasswordAnswer {
        .secrets(JobSecrets(input: JobSecret(utf8: text)), sameForAll: false)
    }

    /// "right" opens any locked file (the job then ends as cancelled: any end but a wrong password is the job's own);
    /// `damaged` fails for its own reason.
    func flow(
        _ answers: [ProtectInspection], _ prompter: ProtectBatchTests.FakePrompter, damaged: Bool = false
    ) -> LockedConversionFlow {
        LockedConversionFlow(
            inspect: { _ in answers }, prompter: prompter,
            submitPlain: { [log] in log.plain.append($0.map(\.lastPathComponent)) },
            attempt: { [log] file, secrets in
                log.attempts.append(file.lastPathComponent)
                log.secrets.append(secrets)
                if damaged { return .failed(.unsupportedInput(.pdfDamaged)) }
                let typed = secrets.input?.withBytes { String(decoding: $0, as: UTF8.self) }
                return typed == "right" ? .cancelled : .failed(.wrongPassword)
            })
    }

    @Test func openFilesGoAtOnceAndTheLockedOneAsksThenRunsAlone() async {
        let prompter = ProtectBatchTests.FakePrompter([answer("right")])
        let outcome = await flow([.plain, .locked(restrictionsOnly: false), .plain], prompter).run(files, near: nil)
        #expect(log.plain == [["a.pdf", "c.zip"]])
        #expect(prompter.asked.map(\.files) == [["b.pdf"]] && prompter.asked.map(\.mode) == [.open])
        #expect(log.attempts == ["b.pdf"])
        #expect(outcome.skipped.isEmpty && !outcome.unavailable)
    }

    @Test func aWrongPasswordAsksAgainAndEverySecretIsWiped() async {
        let prompter = ProtectBatchTests.FakePrompter([answer("wrong"), answer("right")])
        _ = await flow([.locked(restrictionsOnly: false)], prompter).run([files[0]], near: nil)
        #expect(prompter.retried == [["a.pdf"]] && log.attempts == ["a.pdf", "a.pdf"])
        #expect(log.plain.isEmpty)
        #expect(log.secrets.count == 2 && log.secrets.allSatisfy { $0.all.allSatisfy(\.isWiped) })
    }

    @Test func cancelSkipsOnlyThatFileAndSaysItNeedsAPassword() async {
        let prompter = ProtectBatchTests.FakePrompter([.cancelled, answer("right")])
        let locked = ProtectInspection.locked(restrictionsOnly: false)
        let outcome = await flow([locked, .plain, locked], prompter).run(files, near: nil)
        #expect(outcome.skipped == [files[0]] && log.attempts == ["c.zip"])
        #expect(outcome.notice == .failed(ActionCard(title: "Needs a password", lines: ["a.pdf"])))
    }

    @Test func whenNoSheetCanOpenTheOpenFilesStillConvert() async {
        let prompter = ProtectBatchTests.FakePrompter([.unavailable])
        let outcome = await flow([.plain, .locked(restrictionsOnly: false)], prompter).run(
            Array(files.prefix(2)), near: nil)
        #expect(log.plain == [["a.pdf"]] && outcome.unavailable)
        #expect(outcome.notice == .failed(ActionCard(title: ToolWindowCoordinator.windowBusy, lines: ["b.pdf"])))
    }

    @Test func aBusyWindowStillNamesEveryFileThatDidNotRun() async {
        let prompter = ProtectBatchTests.FakePrompter([.cancelled, .unavailable, answer("right")])
        let locked = ProtectInspection.locked(restrictionsOnly: false)
        let outcome = await flow([locked, locked, locked], prompter).run(files, near: nil)
        #expect(outcome.skipped == files && log.attempts.isEmpty && prompter.asked.count == 2)
        #expect(
            outcome.notice
                == .failed(
                    ActionCard(title: ToolWindowCoordinator.windowBusy, lines: ["a.pdf", "b.pdf", "c.zip"])))
    }

    /// Their own jobs say what is wrong.
    @Test func refusedFilesGoWithTheOpenOnes() async {
        let prompter = ProtectBatchTests.FakePrompter([])
        let outcome = await flow([.refused(.unsupportedInput(.pdfDamaged)), .plain], prompter)
            .run(Array(files.prefix(2)), near: nil)
        #expect(log.plain == [["a.pdf", "b.pdf"]] && prompter.asked.isEmpty && outcome.notice == nil)
    }

    /// Ends each attempt with the next of `ends`; the last one goes on.
    private func flow(
        _ answers: [ProtectInspection], _ prompter: ProtectBatchTests.FakePrompter, ends: [JobState]
    ) -> LockedConversionFlow {
        LockedConversionFlow(
            inspect: { _ in answers }, prompter: prompter,
            submitPlain: { [log] in log.plain.append($0.map(\.lastPathComponent)) },
            attempt: { [log] file, secrets in
                log.attempts.append(file.lastPathComponent)
                log.secrets.append(secrets)
                return ends[min(log.attempts.count, ends.count) - 1]
            })
    }

    private static let needsOwner = JobState.failed(.permissionNeeded(.extract, input: 0))

    /// A PDF with restrictions only opens without a password. Its job runs without one, and the sheet
    /// comes only when the file does not allow copying.
    @Test func aRestrictedFileIsAskedForItsOwnerPasswordOnlyWhenItMustBe() async {
        let owner = JobSecrets(owner: JobSecret(utf8: "owner"))
        let prompter = ProtectBatchTests.FakePrompter([.secrets(owner, sameForAll: false)])
        let restricted = ProtectInspection.locked(restrictionsOnly: true)
        let outcome = await flow([restricted, .plain, restricted], prompter, ends: [Self.needsOwner, .cancelled])
            .run(files, near: nil)
        #expect(log.plain == [["b.pdf"]] && log.attempts == ["a.pdf", "a.pdf", "c.zip"])
        #expect(prompter.asked.map(\.mode) == [.ownerNeeded] && prompter.retried.isEmpty)
        #expect(
            prompter.asked.first?.reason
                == "This PDF doesn't allow copying. Enter its owner password to convert it.")
        #expect(log.secrets.map(\.all.count) == [0, 1, 0])
        #expect(log.secrets[1].input === owner.owner, "a conversion's password opens its input")
        #expect(owner.owner?.isWiped == true && outcome.notice == nil)
    }

    /// The password that opens the file may not be the one that lets it be copied.
    @Test func aUserPasswordWithoutTheRightLeadsToTheOwnerSheet() async {
        let prompter = ProtectBatchTests.FakePrompter([answer("user"), answer("wrong"), answer("owner")])
        _ = await flow(
            [.locked(restrictionsOnly: false)], prompter,
            ends: [Self.needsOwner, .failed(.wrongPassword), .cancelled]
        ).run([files[0]], near: nil)
        #expect(prompter.asked.map(\.mode) == [.open, .ownerNeeded, .ownerNeeded])
        #expect(prompter.retried == [["a.pdf"]] && log.attempts.count == 3)
    }

    /// The user password typed into the owner sheet opens the file, and it still may not be copied.
    @Test func theSamePasswordAgainIsAWrongOne() async {
        let prompter = ProtectBatchTests.FakePrompter([answer("user"), answer("user"), .cancelled])
        let outcome = await flow([.locked(restrictionsOnly: false)], prompter, ends: [Self.needsOwner])
            .run([files[0]], near: nil)
        #expect(prompter.retried == [["a.pdf"]] && outcome.skipped == [files[0]])
    }

    /// No sheet can open any more, but this file may not need one.
    @Test func aRestrictedFileStillRunsWhenNoSheetCanOpen() async {
        let prompter = ProtectBatchTests.FakePrompter([.unavailable])
        let outcome = await flow(
            [.locked(restrictionsOnly: false), .locked(restrictionsOnly: true), .locked(restrictionsOnly: true)],
            prompter, ends: [.cancelled, Self.needsOwner]
        ).run(files, near: nil)
        #expect(log.attempts == ["b.pdf", "c.zip"])
        #expect(outcome.skipped == [files[0], files[2]] && outcome.unavailable)
    }

    // MARK: ZIPs

    private var zips: [URL] { ["a.zip", "b.zip"].map { URL(fileURLWithPath: "/in/" + $0) } }

    @Test func aPlainZipConvertsAtOnceAndTheLockedOneAfterItsSheet() async {
        let prompter = ProtectBatchTests.FakePrompter([answer("wrong"), answer("right")])
        let outcome = await flow([.locked(restrictionsOnly: false), .plain], prompter).run(zips, near: nil)
        #expect(log.plain == [["b.zip"]] && log.attempts == ["a.zip", "a.zip"])
        #expect(prompter.asked.map(\.files) == [["a.zip"], ["a.zip"]] && prompter.retried == [["a.zip"]])
        #expect(log.secrets.allSatisfy { $0.newUser == nil && $0.owner == nil })
        #expect(outcome.notice == nil)
    }

    @Test func aCancelledZipIsListedAsNeedingAPassword() async {
        let prompter = ProtectBatchTests.FakePrompter([.cancelled])
        let outcome = await flow([.locked(restrictionsOnly: false), .plain], prompter).run(zips, near: nil)
        #expect(log.plain == [["b.zip"]] && log.attempts.isEmpty)
        #expect(outcome.notice == .failed(ActionCard(title: "Needs a password", lines: ["a.zip"])))
    }

    /// Any engine that says `passwordRequired` gets the same sheets through the real service.
    @Test func anEngineThatNeedsAPasswordDrivesTheSameFlow() async throws {
        let dir = try TempDir()
        let file = try dir.file("a.pdf", "%PDF-1.7\n")
        let engine = LockedPDFStub()
        let service = ConversionService(
            scheduler: JobScheduler(engines: [engine], records: nil), engines: [engine])
        var last: JobState?
        let prompter = ProtectBatchTests.FakePrompter([answer("wrong"), answer("right")])
        let flow = LockedConversionFlow(
            inspect: { $0.map { _ in .locked(restrictionsOnly: false) } }, prompter: prompter, submitPlain: { _ in },
            attempt: { file, secrets in
                let state = await service.convert([file], to: .png, secrets: [file: secrets])[file]
                last = state
                return state ?? .cancelled
            })
        let outcome = await flow.run([file], near: nil)
        #expect(prompter.retried == [["a.pdf"]] && outcome.notice == nil)
        #expect(last?.published?.url.lastPathComponent == "a.png")
    }

    @Test func anotherErrorEndsTheAskingForThatFile() async {
        let prompter = ProtectBatchTests.FakePrompter([answer("right")])
        let outcome = await flow([.locked(restrictionsOnly: false)], prompter, damaged: true).run([files[0]], near: nil)
        #expect(prompter.retried.isEmpty && outcome.skipped.isEmpty && outcome.notice == nil)
    }
}

/// Converts a PDF to PNG once it gets the password "right".
private struct LockedPDFStub: Engine {
    let id = EngineID.image

    func handles(_ pair: ConversionPair) -> Bool { pair == ConversionPair(source: .pdf, target: .png) }
    func availability(of pair: ConversionPair) async -> RouteAvailability { .available }

    func prepare(_ request: JobRequest, workspace: JobWorkspace) async throws(JobError) -> ExecutionPlan {
        throw .passwordRequired
    }

    func prepare(_ request: JobRequest, workspace: JobWorkspace, secrets: JobSecrets?) async throws(JobError)
        -> ExecutionPlan
    {
        guard secrets?.input?.withBytes({ String(decoding: $0, as: UTF8.self) }) == "right" else {
            throw .passwordRequired
        }
        do {
            return try ExecutionPlan(
                engine: id, stages: [.ffmpeg(FFmpegStage(argv: ["stub"], expectedDurationMicros: nil))],
                stageWeights: [1], lanes: [.cpu], outputFormat: .png, stagedFile: workspace.stagedFile)
        } catch {
            throw .internalInvariant("stub plan")
        }
    }

    func execute(_ plan: ExecutionPlan, context: ExecutionContext) async throws(JobError) -> StagedOutput {
        guard (try? Data("png".utf8).write(to: plan.stagedFile)) != nil else { throw .diskFull }
        return StagedOutput(format: .png, url: plan.stagedFile, byteCount: 3)
    }

    func verify(_ output: StagedOutput, plan: ExecutionPlan) async throws(JobError) {}
}
