import Foundation
import ZivletActions
import ZivletCore
import ZivletRuntime

/// Starts the conversions and PDF tools whose files may be locked: from the wheel, from a tool's window
/// and from Retry, always through the password flows. Each batch is announced just before it starts, so that its card
/// opens where the drop was and a cancelled sheet leaves nothing behind.
public final class PDFToolRunner {
    private let jobs: any LockableJobs
    private let prompter: any PasswordPrompting
    private let expect: (BatchOrigin) -> Void
    private let present: (ActionResult, CGPoint?) -> Void

    /// `expect` tells the result presenters that a batch is coming; `present` shows what did not run.
    public init(
        jobs: any LockableJobs, prompter: any PasswordPrompting, expect: @escaping (BatchOrigin) -> Void,
        present: @escaping (ActionResult, CGPoint?) -> Void
    ) {
        self.jobs = jobs
        self.prompter = prompter
        self.expect = expect
        self.present = present
    }

    /// A conversion of these files may have to ask for a password.
    public static func mayBeLocked(_ files: [URL]) -> Bool {
        PDFToolRouting.formats(files).contains { $0.map(LockableInputs.conversion.contains) ?? false }
    }

    public func convert(_ files: [URL], to target: FormatID, from origin: BatchOrigin) async {
        let (jobs, expect) = (jobs, expect)
        let flow = LockedConversionFlow(
            inspect: { await jobs.inspectLocks($0) }, prompter: prompter,
            submitPlain: { files in
                expect(origin)
                _ = await jobs.convert(files, to: target)
            },
            attempt: { file, secrets in
                expect(origin)
                return await jobs.convert([file], to: target, secrets: [file: secrets])[file] ?? .cancelled
            })
        say(await flow.run(files, near: origin.point), origin)
    }

    public func run(_ request: PDFToolRequest, from origin: BatchOrigin) async {
        let (jobs, expect) = (jobs, expect)
        let flow = PDFToolFlow(
            inspect: { await jobs.inspectLocks($0) }, prompter: prompter,
            submit: { files, spec, secrets in
                expect(origin)
                return await jobs.runPDFTool(files, spec: spec, secrets: secrets)
            })
        say(await flow.run(request.spec, on: request.files, near: origin.point), origin)
    }

    public func retry(_ retry: ConversionRetry, from origin: BatchOrigin) async {
        await convert(retry.files, to: retry.target, from: origin)
    }

    public func retry(_ retry: PDFToolRetry, from origin: BatchOrigin) async {
        await run(PDFToolRequest(files: retry.files, spec: retry.spec), from: origin)
    }

    private func say(_ outcome: LockedConversionFlow.Outcome, _ origin: BatchOrigin) {
        if let notice = outcome.notice { present(notice, origin.point) }
    }
}
