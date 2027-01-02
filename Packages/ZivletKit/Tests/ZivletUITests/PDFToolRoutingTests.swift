import Foundation
import Testing
import ZivletActions
import ZivletCore
import ZivletRuntime
import ZivletSettings

@testable import ZivletUI

@Suite("Where a PDF tool's drop goes")
@MainActor
struct PDFToolRoutingTests {
    typealias Route = PDFToolRouting.Route

    @Test(arguments: [
        (ToolID.pdfSplit, 1, false, Route.splitEveryPage), (.pdfSplit, 3, false, .splitEveryPage),
        (.pdfSplit, 1, true, .window(.split)), (.pdfCombine, 2, false, .window(.merge)),
        (.pdfCombine, 2, true, .window(.merge)), (.shrink, 1, false, .window(.compress)),
        (.shrink, 4, true, .window(.compress)),
    ])
    func pdfsGoToTheirToolOrItsWindow(_ tool: ToolID, _ count: Int, _ optionHeld: Bool, _ route: Route) {
        let formats = Array(repeating: FormatID?.some(.pdf), count: count)
        #expect(PDFToolRouting.route(tool: tool, formats: formats, optionHeld: optionHeld) == route)
    }

    /// COMPRESS is offered for pictures and films too, and a mixed drop belongs to no PDF tool.
    @Test(arguments: [ToolID.shrink, .pdfSplit, .pdfCombine], [[FormatID.png], [.pdf, .png], [.pdf, nil], []])
    func anythingElseIsNotMine(_ tool: ToolID, _ formats: [FormatID?]) {
        for optionHeld in [false, true] {
            #expect(PDFToolRouting.route(tool: tool, formats: formats, optionHeld: optionHeld) == .notMine)
        }
    }

    @Test func otherToolsAndAMergeOfOneFileAreNotMine() {
        #expect(PDFToolRouting.route(tool: .copyText, formats: [.pdf], optionHeld: false) == .notMine)
        #expect(PDFToolRouting.route(tool: .pdfCombine, formats: [.pdf], optionHeld: false) == .notMine)
    }

    @Test func aFilesNameSaysItsFormat() {
        let files = ["a.PDF", "b.png"].map { URL(filePath: "/tmp/\($0)") }
        #expect(PDFToolRouting.formats(files) == [.pdf, .png])
    }

    @Test func theWindowsContentFollowsTheTool() throws {
        let store = ToolOptionsStore(defaults: try #require(UserDefaults(suiteName: "route-\(UUID().uuidString)")))
        let contents = PDFToolContents(store: store, facts: { $0.map { _ in .locked } }, submit: { _ in })
        let pdfs = ["a.pdf", "b.pdf"].map { URL(filePath: "/tmp/\($0)") }
        #expect(contents.content(for: .shrink, urls: pdfs)?.model.title == "Compress PDFs")
        #expect(contents.content(for: .pdfSplit, urls: [pdfs[0]])?.model.title == "Split PDF")
        #expect(contents.content(for: .pdfCombine, urls: pdfs)?.model.title == "Merge PDFs")
        #expect(contents.content(for: .shrink, urls: [URL(filePath: "/tmp/a.png")]) == nil)
    }
}

/// Conversions and PDF tools whose files may be locked, from the drop to the batches.
@Suite("Running PDF jobs from the wheel, a window or Retry")
@MainActor
struct PDFToolRunnerTests {
    private static let files = ["a.pdf", "b.pdf"].map { URL(filePath: "/tmp/\($0)") }
    private static let origin = BatchOrigin(point: CGPoint(x: 3, y: 4), route: .notch)

    /// Records the batches in order, and how many were expected when each began.
    private final class FakeJobs: LockableJobs, @unchecked Sendable {
        let locked: Set<String>
        var log: [String] = []

        init(locked: Set<String>) { self.locked = locked }

        @MainActor private func add(_ line: String) { log.append(line) }

        func inspectLocks(_ files: [URL]) async -> [ProtectInspection] {
            files.map { locked.contains($0.lastPathComponent) ? .locked(restrictionsOnly: false) : .plain }
        }

        func convert(_ urls: [URL], to target: FormatID) async -> BatchID {
            await add("convert \(Self.names(urls)) to \(target.rawValue)")
            return BatchID()
        }

        func convert(_ files: [URL], to target: FormatID, secrets: [URL: JobSecrets]) async -> [URL: JobState] {
            await add("convert locked \(Self.names(files)) to \(target.rawValue), \(secrets.count) secret")
            return [files[0]: .cancelled]
        }

        func runPDFTool(_ files: [URL], spec: PDFToolSpec, secrets: [URL: JobSecrets]) async -> [URL: JobState] {
            await add("\(spec.workingTitle) \(Self.names(files)), \(secrets.count) secret")
            return [files[0]: .cancelled]
        }

        static func names(_ files: [URL]) -> String { files.map(\.lastPathComponent).joined(separator: "+") }
    }

    private func answer() -> PasswordAnswer {
        .secrets(JobSecrets(input: JobSecret(utf8: "typed")), sameForAll: false, restrictions: nil)
    }

    private final class Seen {
        var origins: [BatchOrigin] = []
        var notices: [ActionResult] = []
    }

    private func runner(_ jobs: FakeJobs, _ answers: [PasswordAnswer], _ seen: Seen) -> PDFToolRunner {
        PDFToolRunner(
            jobs: jobs, prompter: ProtectBatchTests.FakePrompter(answers),
            expect: { origin in
                seen.origins.append(origin)
                jobs.log.append("expect")
            }, present: { result, _ in seen.notices.append(result) })
    }

    @Test func aConversionRunsWhatIsOpenAtOnceAndAsksForTheRest() async {
        let (jobs, seen) = (FakeJobs(locked: ["b.pdf"]), Seen())
        await runner(jobs, [answer()], seen).convert(Self.files, to: .jpg, from: Self.origin)
        #expect(
            jobs.log == ["expect", "convert a.pdf to jpg", "expect", "convert locked b.pdf to jpg, 1 secret"])
        #expect(seen.origins == [Self.origin, Self.origin] && seen.notices.isEmpty)
    }

    @Test func aCancelledSheetIsSaidAndStartsNoBatch() async {
        let (jobs, seen) = (FakeJobs(locked: ["a.pdf"]), Seen())
        await runner(jobs, [.cancelled], seen).convert([Self.files[0]], to: .png, from: Self.origin)
        #expect(jobs.log.isEmpty && seen.origins.isEmpty)
        #expect(seen.notices == [.failed(ActionCard(title: "Needs a password", lines: ["a.pdf"]))])
    }

    @Test func aToolsBatchesAreExpectedWhereTheDropWas() async {
        let (jobs, seen) = (FakeJobs(locked: ["b.pdf"]), Seen())
        await runner(jobs, [answer()], seen)
            .run(PDFToolRequest(files: Self.files, spec: .merge(others: [])), from: Self.origin)
        #expect(jobs.log == ["expect", "Merging a.pdf+b.pdf, 1 secret"])
        #expect(seen.origins == [Self.origin])
    }

    /// A locked file's Retry asks for its password again and never runs without one.
    @Test func retryGoesThroughTheSheetForConversionsAndTools() async {
        let (jobs, seen) = (FakeJobs(locked: ["a.pdf"]), Seen())
        let runner = runner(jobs, [answer(), answer()], seen)
        let file = [Self.files[0]]
        await runner.retry(ConversionRetry(files: file, target: .png), from: Self.origin)
        await runner.retry(PDFToolRetry(files: file, spec: .split(.oddEven)), from: Self.origin)
        #expect(
            jobs.log == [
                "expect", "convert locked a.pdf to png, 1 secret", "expect", "Splitting a.pdf, 1 secret",
            ])
    }

    @Test func onlyFilesThatCanBeLockedNeedTheSheet() {
        func url(_ name: String) -> URL { URL(filePath: "/tmp/\(name)") }
        #expect(PDFToolRunner.mayBeLocked([url("a.png"), url("b.pdf")]))
        #expect(PDFToolRunner.mayBeLocked([url("a.zip")]))
        #expect(!PDFToolRunner.mayBeLocked([url("a.png"), url("b.mov"), url("c")]))
    }
}
