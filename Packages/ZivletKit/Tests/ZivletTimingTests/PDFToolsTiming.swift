import EnginePDF
import EngineTestSupport
import Foundation
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

/// The PDF tools' budgets: a merge of three small files within 100 ms, and 63 pages split into 16
/// files within 1 s. Judged by `make timing` below the load limit, on the engine's prepare, execute and
/// verify in this process; the trip to the worker and the move into place are not in it.
@Suite("PDF merge and split wall time", .enabled(if: TimingGate.isEnabled()), .serialized)
struct PDFToolsTiming {
    static let mergeBudget = Duration.milliseconds(100)
    static let splitBudget = Duration.seconds(1)
    /// After one warm-up, which loads the PDF frameworks.
    static let samples = 5

    private static func item(_ url: URL) throws -> InputItem {
        try InputItem(url: url, format: .pdf, byteCount: Int64(Data(contentsOf: url).count))
    }

    /// One job in a staging folder of its own, as the worker runs it.
    private static func job(_ spec: PDFToolSpec, _ source: URL, in dir: TempDir) async throws -> StagedOutput {
        let job = JobID()
        let staged = try dir.folder(".zivlet-\(job)").appending(path: "staged.pdf")
        try Data().write(to: staged)
        let workspace = JobWorkspace(job: job, stagedFile: staged)
        let request = try JobRequest(
            id: job, input: item(source),
            operation: .pdfTool(spec), destination: dir.url)
        let engine = PDFEngine()
        let plan = try await engine.prepare(request, workspace: workspace, secrets: nil)
        let output = try await engine.execute(plan, context: ExecutionContext(), secrets: nil)
        try await engine.verify(output, plan: plan, secrets: nil)
        return output
    }

    /// The median of the runs after the warm-up, reported and judged.
    private static func judge(
        _ label: String, budget: Duration, _ run: () async throws -> Void
    ) async throws {
        try await run()
        let clock = ContinuousClock()
        var times: [Duration] = []
        for _ in 0..<samples { times.append(try await clock.measure { try await run() }) }
        let median = try Durations(times).percentile(50)
        TimingGate.report(
            "\(label) median \(TimingGate.milliseconds(median)) of \(TimingGate.milliseconds(budget))")
        #expect(median < budget)
    }

    @Test func threeSmallFilesAreMergedWithinTheBudget() async throws {
        let dir = try TempDir()
        let files = try ["a.pdf", "b.pdf", "c.pdf"].map { try PDFFixtures.plain(in: dir.url, name: $0, pages: 3) }
        let others = try files.dropFirst().map(Self.item)
        try await Self.judge("PDF merge 3 × 3 pages", budget: Self.mergeBudget) {
            _ = try await Self.job(.merge(others: others), files[0], in: dir)
        }
    }

    @Test func sixtyThreePagesAreSplitWithinTheBudget() async throws {
        let dir = try TempDir()
        let source = try PDFFixtures.plain(in: dir.url, name: "booklet.pdf", pages: 63)
        try await Self.judge("PDF split 63 pages every 4", budget: Self.splitBudget) {
            let output = try await Self.job(.split(.every(4)), source, in: dir)
            #expect(output.itemCount == 16)
        }
    }
}
