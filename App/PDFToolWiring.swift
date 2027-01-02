import AppKit
import ZivletActions
import ZivletCore
import ZivletRuntime
import ZivletSettings
import ZivletUI

/// The PDF tools in the app: SPLIT at once, the contents of the Compress, Split and Merge windows, and
/// every conversion and Retry of files that may be locked. What goes where and when a password is asked for is decided
/// in `PDFToolRouting` and `PDFToolRunner`.
@MainActor
final class PDFToolWiring {
    private let conversions: ConversionService
    private let expectBatch: @MainActor (BatchOrigin) -> Void
    private let runner: PDFToolRunner
    private let options = ToolOptionsStore()

    /// `expectBatch` tells the result presenters where a batch is coming from, once per batch; `present` shows what
    /// did not run near the drop or on the island.
    init(
        conversions: ConversionService, prompter: any PasswordPrompting,
        present: @escaping @MainActor (ActionResult, CGPoint?) -> Void,
        expectBatch: @escaping @MainActor (BatchOrigin) -> Void
    ) {
        self.conversions = conversions
        self.expectBatch = expectBatch
        runner = PDFToolRunner(jobs: conversions, prompter: prompter, expect: expectBatch, present: present)
    }

    /// Runs a PDF tool that needs no window; false leaves the drop to the windows and the other tools.
    func run(_ tool: ToolID, urls: [URL], optionHeld: Bool, near point: CGPoint?) -> Bool {
        let formats = PDFToolRouting.formats(urls)
        guard PDFToolRouting.route(tool: tool, formats: formats, optionHeld: optionHeld) == .splitEveryPage else {
            return false
        }
        start(PDFToolRequest(files: urls, spec: .split(.everyPage)), near: point)
        return true
    }

    /// Converts files that may be locked; false when none can be, so that the conversion starts without a look inside.
    func convert(_ urls: [URL], to format: FormatID, near point: CGPoint?) -> Bool {
        guard PDFToolRunner.mayBeLocked(urls) else { return false }
        Task { [runner] in await runner.convert(urls, to: format, from: BatchOrigin(point: point)) }
        return true
    }

    func retry(_ retry: BatchRetry, from origin: BatchOrigin) {
        Task { [runner] in
            switch retry {
            case .conversion(let retry): await runner.retry(retry, from: origin)
            case .tool(let retry): await runner.retry(retry, from: origin)
            case .protect, .extract: break  // LOCK · UNLOCK's and EXTRACT's own flows (`AppDelegate.retry`)
            }
        }
    }

    /// The window of a PDF tool, whose Apply runs it from `point`.
    func content(for tool: ToolID, urls: [URL], near point: CGPoint?) -> (any WindowToolContent)? {
        PDFToolContents(
            store: options, facts: { [conversions] files in await conversions.pdfFacts(files) },
            submit: { [weak self] request in self?.start(request, near: point) }
        )
        .content(for: tool, urls: urls)
    }

    #if DEBUG
        /// A step of the PDF smoke: the same flows with a scripted prompter; returns once its files are in place.
        func run(_ job: PDFDemoJob, files: [URL], prompter: any PasswordPrompting) async {
            await job.run(files, jobs: conversions, prompter: prompter, expect: expectBatch)
        }
    #endif

    private func start(_ request: PDFToolRequest, near point: CGPoint?) {
        Task { [runner] in await runner.run(request, from: BatchOrigin(point: point)) }
    }
}
