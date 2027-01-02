import CoreGraphics
import Foundation
import NotchTestSupport
import Synchronization
import TestSupport
import Testing
import ZivletActions
import ZivletCore
import ZivletEngineKit
import ZivletNotch
import ZivletRuntime

@testable import ZivletUI

/// A merge that is asked for a password again shows one card, for its end: the real flow and service, and both result
/// presenters.
@Suite("A wrong password in a merge leaves no card of its own")
@MainActor
struct MergePasswordCardTests {
    /// A merge that ends with each of `errors` in turn, and then works.
    private final class RefusingEngine: Engine {
        let id = EngineID.pdf
        let errors: Mutex<[JobError]>

        init(_ errors: [JobError]) { self.errors = Mutex(errors) }

        func handles(_ pair: ConversionPair) -> Bool { true }
        func availability(of pair: ConversionPair) async -> RouteAvailability { .available }
        func verify(_ output: StagedOutput, plan: ExecutionPlan) async throws(JobError) {}

        func prepare(_ request: JobRequest, workspace: JobWorkspace) async throws(JobError) -> ExecutionPlan {
            do {
                return try ExecutionPlan(
                    engine: id, stages: [.ffmpeg(FFmpegStage(argv: ["merge"], expectedDurationMicros: nil))],
                    stageWeights: [1], lanes: [.cpu], outputFormat: .pdf, stagedFile: workspace.stagedFile)
            } catch { throw .internalInvariant("plan") }
        }

        func execute(_ plan: ExecutionPlan, context: ExecutionContext) async throws(JobError) -> StagedOutput {
            if let error = errors.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) { throw error }
            do { try Data("merged".utf8).write(to: plan.stagedFile) } catch { throw .writeFailed("test") }
            return StagedOutput(format: .pdf, url: plan.stagedFile, byteCount: 6)
        }
    }

    /// The service, with a second file that needs its password.
    private struct Jobs: LockableJobs {
        let service: ConversionService

        func inspectLocks(_ files: [URL]) async -> [ProtectInspection] {
            files.indices.map { $0 == 1 ? .locked(restrictionsOnly: false) : .plain }
        }
        func convert(_ urls: [URL], to target: FormatID) async -> BatchID {
            await service.convert(urls, to: target)
        }
        func convert(_ files: [URL], to target: FormatID, secrets: [URL: JobSecrets]) async -> [URL: JobState] {
            await service.convert(files, to: target, secrets: secrets)
        }
        func runPDFTool(_ files: [URL], spec: PDFToolSpec, secrets: [URL: JobSecrets]) async -> [URL: JobState] {
            await service.runPDFTool(files, spec: spec, secrets: secrets)
        }
    }

    /// What is on screen when everything is over.
    private struct Shown {
        /// Holds the files while the jobs run.
        let dir: TempDir
        let finished: [BatchSnapshot]
        let hud: ResultHUD
        let rig: NotchRig
        let notices: [ActionResult]
        let service: ConversionService

        @MainActor var notchBatches: [BatchSnapshot] {
            rig.hud.board.items.values.flatMap { $0 }.compactMap(\.snapshot)
        }

        @MainActor func close() {
            for snapshot in finished { hud.close(snapshot.batch) }
            rig.hosts.close()
        }
    }

    private func merge(_ errors: [JobError], answers: [PasswordAnswer], batches: Int) async throws -> Shown {
        let dir = try TempDir(prefix: "zivlet-merge-card")
        let files = try ["a.pdf", "b.pdf"].map { try dir.file($0, "%PDF-1.7\n") }
        let scheduler = JobScheduler(engines: [RefusingEngine(errors)], records: nil)
        let service = ConversionService(scheduler: scheduler)
        let hud = ResultHUD(
            screens: { [CGRect(x: -5000, y: -5000, width: 1440, height: 900)] }, clock: ManualClock())
        let rig = try NotchRig.notch()
        var notices: [ActionResult] = []
        let runner = PDFToolRunner(
            jobs: Jobs(service: service), prompter: ProtectBatchTests.FakePrompter(answers),
            expect: { hud.prepare(near: $0.point) }, present: { result, _ in notices.append(result) })

        await runner.run(PDFToolRequest(files: files, spec: .merge(others: [])), from: BatchOrigin(point: nil))

        var finished: [BatchSnapshot] = []
        for await snapshot in service.snapshots {
            hud.show(snapshot)
            rig.hud.show(snapshot)
            if snapshot.isFinished { finished.append(snapshot) }
            if finished.count == batches { break }
        }
        return Shown(dir: dir, finished: finished, hud: hud, rig: rig, notices: notices, service: service)
    }

    private func typed() -> PasswordAnswer {
        .secrets(JobSecrets(input: JobSecret(utf8: randomText())), sameForAll: false, restrictions: nil)
    }

    private func randomText() -> String { UUID().uuidString }

    @Test(arguments: [
        [JobError.wrongPasswordForInput(1)], [.wrongPasswordForInput(1), .wrongPasswordForInput(1)],
        [.permissionNeeded(.allPermissions, input: 0)],
    ])
    func onlyTheMergeThatWorkedIsShown(_ errors: [JobError]) async throws {
        let answers = (0...errors.count).map { _ in typed() }
        let shown = try await merge(errors, answers: answers, batches: errors.count + 1)
        defer { shown.close() }

        let last = try #require(shown.finished.last)
        #expect(last.outputs.count == 1 && shown.notices.isEmpty)
        #expect(shown.hud.panelFrames.count == 1)
        #expect(shown.notchBatches.map(\.batch) == [last.batch])
        for snapshot in shown.finished { #expect(await shown.service.takeRetry(of: snapshot.batch) == nil) }
    }

    /// The flow says which file was not opened; a card beside that would say it twice.
    @Test func aCancelledSecondSheetLeavesTheNoticeOnly() async throws {
        let shown = try await merge([.wrongPasswordForInput(1)], answers: [typed(), .cancelled], batches: 1)
        defer { shown.close() }

        #expect(shown.hud.panelFrames.isEmpty && shown.notchBatches.isEmpty)
        #expect(shown.notices == [.failed(ActionCard(title: "Needs a password", lines: ["b.pdf"]))])
    }

    /// Nobody asks for a password the merge has no file for, nor after any other failure: these keep their card.
    @Test(arguments: [JobError.wrongPasswordForInput(7), .wrongPasswordForInput(-1), .stalled])
    func aMergeNobodyAsksAboutKeepsItsCardAndRetry(_ error: JobError) async throws {
        let shown = try await merge([error], answers: [typed()], batches: 1)
        defer { shown.close() }

        #expect(shown.hud.panelFrames.count == 1 && shown.notchBatches.count == 1)
        let batch = try #require(shown.finished.first?.batch)
        #expect(await shown.service.takeRetry(of: batch) != nil)
    }
}
