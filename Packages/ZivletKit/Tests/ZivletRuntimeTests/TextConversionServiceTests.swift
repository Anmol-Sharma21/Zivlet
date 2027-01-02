import EngineVision
import Foundation
import Synchronization
import Testing
import ZivletCore
import ZivletEngineKit

@testable import ZivletRuntime

/// What the app adds to a conversion of a PDF to text: the languages of Copy Text's choice, and the line
/// that says why the first one may take minutes.
@Suite("A PDF on its way to text")
struct TextConversionServiceTests {
    /// Keeps every request it is asked to plan.
    private struct Recorder: Engine {
        let requests: Mutexed
        final class Mutexed: Sendable { let all = Mutex<[JobRequest]>([]) }
        let fake = FakeEngine()
        var id: EngineID { fake.id }

        func handles(_ pair: ConversionPair) -> Bool { true }
        func availability(of pair: ConversionPair) async -> RouteAvailability { .available }
        func prepare(_ request: JobRequest, workspace: JobWorkspace) async throws(JobError) -> ExecutionPlan {
            requests.all.withLock { $0.append(request) }
            return try await fake.prepare(request, workspace: workspace)
        }
        func execute(_ plan: ExecutionPlan, context: ExecutionContext) async throws(JobError) -> StagedOutput {
            try await fake.execute(plan, context: context)
        }
        func verify(_ output: StagedOutput, plan: ExecutionPlan) async throws(JobError) {}
    }

    private func service(
        _ box: Sandbox, _ seen: Recorder.Mutexed, languages: [LanguageTag] = [.hindi, .english], isPrepared: Bool = true
    ) -> ConversionService {
        ConversionService(
            scheduler: JobScheduler(
                engines: [Recorder(requests: seen)], lanes: .standard(performanceCores: 2), records: nil),
            factory: JobRequestFactory(fallbackFolder: box.dir), recognitionLanguages: { languages },
            recognitionIsPrepared: { isPrepared })
    }

    @Test(arguments: [(FormatID.txt, ["hi-Deva", "en-Latn"]), (.md, ["hi-Deva", "en-Latn"]), (.jpg, [])])
    func onlyAConversionToTextCarriesTheLanguages(target: FormatID, expected: [String]) async throws {
        let box = try Sandbox()
        let seen = Recorder.Mutexed()
        let file = try box.file("a.pdf", "%PDF-1.7\n")
        let service = service(box, seen)
        _ = await service.snapshots(until: service.convert([file], to: target))
        _ = await service.convert([file], to: target, secrets: [:])
        #expect(seen.all.withLock { $0.map(\.recognitionLanguages) } == [expected, expected])
    }

    /// The choice may hold more than a request takes.
    @Test func atMostFourLanguagesAreSent() async throws {
        let box = try Sandbox()
        let seen = Recorder.Mutexed()
        let many = ["hi", "en", "fr", "de", "it"].map { LanguageTag(code: $0, script: "Latn") }
        let service = service(box, seen, languages: many)
        _ = await service.convert([try box.file("a.pdf", "%PDF-1.7\n")], to: .txt, secrets: [:])
        #expect(seen.all.withLock { $0.first?.recognitionLanguages } == ["hi-Latn", "en-Latn", "fr-Latn", "de-Latn"])
    }

    @Test(arguments: [(FormatID.txt, false, true), (.txt, true, false), (.jpg, false, false)])
    func theFirstSnapshotKnowsWhetherRecognitionMustBePrepared(
        target: FormatID, isPrepared: Bool, expected: Bool
    ) async throws {
        let box = try Sandbox()
        let service = service(box, .init(), isPrepared: isPrepared)
        let batch = await service.convert([try box.file("a.pdf", "%PDF-1.7\n")], to: target)
        let first = await service.snapshots(until: batch).first
        #expect(first?.preparesRecognition == expected)
    }

    private func snapshot(_ states: [JobState], prepares: Bool = true) -> BatchSnapshot {
        BatchSnapshot(
            batch: BatchID(), target: .txt,
            items: states.enumerated().map { BatchItem(job: JobID(), name: "\($0.offset).pdf", state: $0.element) },
            isFinished: false, preparesRecognition: prepares)
    }

    @Test(arguments: [nil, 0.0])
    func untilAPageIsReadTheLineSaysWhatItWaitsFor(fraction: Double?) {
        let shown = BatchPresentation.make(snapshot([.running(JobProgress(fraction: fraction)), .queued]))
        #expect(shown.subtitle == "Preparing text recognition (one time)…")
    }

    @Test func fromTheFirstPageOnThePercentIsShown() {
        let first = BatchPresentation.make(snapshot([.running(JobProgress(fraction: 0.5))]))
        #expect(first.subtitle == "0.pdf · 1 of 1 · 50%")
        let second = BatchPresentation.make(
            snapshot([.succeeded(BatchPresentationTests.output), .running(JobProgress(fraction: nil))]))
        #expect(second.subtitle == "1.pdf · 2 of 2 · 50%")
        let prepared = BatchPresentation.make(snapshot([.running(JobProgress(fraction: nil))], prepares: false))
        #expect(prepared.subtitle == "0.pdf · 1 of 1 · 0%")
    }

    @Test func aBatchThatHasNotStartedOrIsRetriedSaysThat() {
        #expect(!snapshot([.queued]).waitsForRecognition)
        #expect(BatchPresentation.make(snapshot([.retrying])).subtitle == BatchPresentation.retryingLine)
    }

    /// The app knows the worker's PDF conversions without starting it, so the wheel offers them.
    @Test func theStandardServiceOffersThePDFEnginesConversions() {
        let engine = ConversionService.pdfEngine(WorkerSelection.standard())
        let converted = ConversionCatalog.standard.pairs.filter(engine.handles)
        #expect(
            Set(converted) == Set([FormatID.jpg, .png, .txt, .md].map { ConversionPair(source: .pdf, target: $0) }))
        #expect(engine.handles(.protectPDF))
    }
}
