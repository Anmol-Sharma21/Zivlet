import Darwin
import EngineVision
import Foundation
import ZivletCore
import ZivletEngineKit

/// The worker's PDF engine: plans LOCK · UNLOCK's jobs, runs a plan's qpdf
/// rewrite into the claimed staged file and checks the result with qpdf and PDFKit. Only the worker hosts it; the
/// app's in-process engines never do, so an untrusted PDF never reaches qpdf inside the app. It also runs the PDF tools
/// and the conversions from PDF. A job's passwords reach each step beside the plan, never inside it.
public struct PDFEngine: Engine {
    static let planMessage = "The PDF engine got a plan it does not run."
    static let stagedFileMessage = "The staged file is not the empty one Zivlet claimed."
    static let writeMessage = "The PDF could not be written."
    static let passwordMessage = "The password could not be passed to the PDF engine."

    static let partsMessage = "The folder does not hold the parts the PDF was split into."
    static let picturesMessage = "The pictures are not what the PDF's pages should have become."
    static let textMessage = "The text of the PDF could not be read back."
    static let strayPasswordMessage = "A password came for a file the PDF job does not have."

    public let id = EngineID.pdf
    let limits: QPDFLimits
    let watchdog: PDFWatchdog
    /// Redraws a PDF's pictures; PDFKit, except in tests of what happens when it does something else.
    var redrawer: QuartzCompressor.Redraw = QuartzCompressor.write

    /// Reads the pages that have no text of their own.
    let recognizer: any TextRecognizing

    public init(
        limits: QPDFLimits = .standard, watchdog: PDFWatchdog = .off,
        recognizer: any TextRecognizing = VisionTextRecognizer()
    ) {
        self.limits = limits
        self.watchdog = watchdog
        self.recognizer = recognizer
    }

    public func handles(_ pair: ConversionPair) -> Bool {
        pair == .protectPDF || ConversionPair.convertedFromPDF.contains(pair)
    }

    public func availability(of pair: ConversionPair) async -> RouteAvailability {
        handles(pair) ? .available : .unavailable([])
    }

    public func prepare(_ request: JobRequest, workspace: JobWorkspace) async throws(JobError) -> ExecutionPlan {
        try await prepare(request, workspace: workspace, secrets: nil)
    }

    public func execute(_ plan: ExecutionPlan, context: ExecutionContext) async throws(JobError) -> StagedOutput {
        try await execute(plan, context: context, secrets: nil)
    }

    public func verify(_ output: StagedOutput, plan: ExecutionPlan) async throws(JobError) {
        try await verify(output, plan: plan, secrets: nil)
    }

    /// Pre-flight of the input with what the mode needs, then a one-stage plan (`PDFEngine+Protect`).
    public func prepare(_ request: JobRequest, workspace: JobWorkspace, secrets: JobSecrets?) async throws(JobError)
        -> ExecutionPlan
    {
        let (engine, source) = (self, request.input.url)
        switch request.operation {
        case .protect(let spec):
            return try await BlockingWork.run { _ throws(JobError) in
                try engine.plan(spec, source: source, workspace: workspace, secrets: secrets)
            }
        case .pdfTool(let tool):
            return try await BlockingWork.run { flag throws(JobError) in
                try engine.plan(tool, request, workspace: workspace, secrets: secrets, flag: flag)
            }
        case .extract: throw .pairNotSupported(request.input.format, request.target)
        case .convert(let target):
            guard handles(request.pair) else { throw .pairNotSupported(request.input.format, target) }
            return try await BlockingWork.run { _ throws(JobError) in
                if JobRequest.readsText(from: .pdf, request.operation) {
                    return try engine.textPlan(request, workspace: workspace, secrets: secrets)
                }
                return try engine.renderPlan(source, target, workspace: workspace, secrets: secrets)
            }
        }
    }

    public func execute(_ plan: ExecutionPlan, context: ExecutionContext, secrets: JobSecrets?) async throws(JobError)
        -> StagedOutput
    {
        let (engine, stage) = (self, try Self.stage(of: plan))
        try Self.refuseStrayPasswords(secrets, for: stage)
        if case .pdfText(let stage) = stage {
            return try await text(stage, staged: plan.stagedFile, secrets: secrets, context: context)
        }
        return try await BlockingWork.run { flag throws(JobError) in
            let run = Run(staged: plan.stagedFile, secrets: secrets, context: context, flag: flag)
            switch stage {
            case .pdf(let stage): return try engine.rewrite(stage, run, notes: plan.notes)
            case .pdfMerge(let stage): return try engine.merge(stage, run)
            case .pdfSplit(let stage): return try engine.split(stage, run)
            case .pdfCompress(let stage): return try engine.compress(stage, run)
            case .pdfRender(let stage): return try engine.render(stage, run)
            case .ffmpeg, .image, .office, .pdfText, .archive: throw .internalInvariant(Self.planMessage)
            }
        }
    }

    public func verify(_ output: StagedOutput, plan: ExecutionPlan, secrets: JobSecrets?) async throws(JobError) {
        let (engine, stage) = (self, try Self.stage(of: plan))
        try Self.refuseStrayPasswords(secrets, for: stage)
        try await BlockingWork.run { flag throws(JobError) in
            let run = Run(staged: output.url, secrets: secrets, context: ExecutionContext(), flag: flag)
            switch stage {
            case .pdf(let stage):
                let check = try Self.check(stage, secrets)
                try engine.verify(output.url, pageCount: stage.pageCount, check)
            case .pdfMerge(let stage):
                let check = Check(expectations: Self.check(stage), secrets: nil)
                try engine.verify(output.url, pageCount: stage.pageCount, check)
            case .pdfSplit(let stage): try engine.verify(output, stage, run)
            case .pdfCompress(let stage): try engine.verify(output, stage, run)
            case .pdfRender(let stage): try engine.verify(output, stage, run)
            case .pdfText(let stage): try engine.verify(output, stage)
            case .ffmpeg, .image, .office, .archive: throw .internalInvariant(Self.planMessage)
            }
        }
    }

    /// One written file held to what its stage says of it.
    func verify(_ file: URL, pageCount: Int, _ check: Check, reopening: Bool = true) throws(JobError) {
        do throws(PDFEngineError) {
            _ = try watchdog.guarding(inputBytes: Self.size(of: file)) { () throws(PDFEngineError) in
                try PDFVerify.verify(
                    file, pageCount: pageCount, expect: check.expectations, secrets: check.secrets, limits: limits,
                    reopening: reopening)
            }
        } catch {
            throw .verificationFailed(Self.verifyMessage(error))
        }
    }

    /// LOCK · UNLOCK's rewrite of its one input.
    private func rewrite(_ stage: PDFStage, _ run: Run, notes: [PlanNote]) throws(JobError) -> StagedOutput {
        try run.checkRoom(for: Self.size(of: stage.source))
        let (staged, secrets) = (run.staged, run.secrets)
        let write = try Self.write(stage, secrets)
        try Self.releaseClaim(staged)
        try Self.write(write, stage.source, to: staged, limits: limits, watchdog: watchdog)
        let withdrawn = Self.withdrawnNotes(notes, staged: staged, secrets: secrets)
        return StagedOutput(format: .pdf, url: staged, byteCount: Self.size(of: staged), withdrawnNotes: withdrawn)
    }

    /// One write under the watchdog, opening the input with each Unicode form of its password until one opens it (the
    /// form prepare found); a failed write leaves nothing behind, so the next form starts clean.
    private static func write(
        _ write: Write, _ source: URL, to staged: URL, limits: QPDFLimits, watchdog: PDFWatchdog
    ) throws(JobError) {
        let attempt = { (password: JobSecret?) throws(JobError) -> Bool in
            do throws(PDFEngineError) {
                try watchdog.guarding(inputBytes: size(of: source)) { () throws(PDFEngineError) in
                    try QPDFWriterBridge.write(source, password: password, limits: limits, mode: write.mode, to: staged)
                }
                return true
            } catch {
                guard error == .wrongPassword else { throw jobError(error) }
                return false
            }
        }
        guard let password = write.password else {
            guard try attempt(nil) else { throw .wrongPassword }
            return
        }
        var written = false
        try PasswordForms.eachForm(of: password) { form throws(JobError) in
            written = try attempt(form)
            return written
        }
        guard written else { throw .wrongPassword }
    }

    /// The job error for a shim error; none carries a path or qpdf's own words.
    static func jobError(_ error: PDFEngineError) -> JobError {
        switch error {
        case .wrongPassword: .wrongPassword
        case .unsupportedEncryption: .unsupportedEncryption
        case .damaged: .unsupportedInput(.pdfDamaged)
        case .limit: .unsupportedInput(.pdfTooComplex)
        case .io, .internalFailure: .writeFailed(writeMessage)
        case .outputExists: .internalInvariant(stagedFileMessage)
        case .unusablePassword: .internalInvariant(passwordMessage)
        case .stopped: .cancelled
        case .outputTooLarge: .diskFull
        case .verifyFailed(let failure): .verificationFailed(failure.message)
        }
    }

    private static func verifyMessage(_ error: PDFEngineError) -> String {
        switch error {
        case .limit: "The PDF is too complex to check."
        case .verifyFailed(let failure): failure.message
        default: PDFVerifyFailure.check.message
        }
    }

    /// The one step of a plan for this engine.
    static func stage(of plan: ExecutionPlan) throws(JobError) -> Stage {
        guard plan.engine == .pdf, plan.stages.count == 1, let stage = plan.stages.first else {
            throw .internalInvariant(planMessage)
        }
        return stage
    }

    /// The runtime claims an empty staged file in a private folder; the shim creates its output exclusively, so
    /// the empty claim is removed first, and anything else at that name is left alone.
    static func releaseClaim(_ staged: URL) throws(JobError) {
        var info = stat()
        guard lstat(staged.path, &info) == 0 else {
            if errno == ENOENT { return }
            throw .internalInvariant(stagedFileMessage)
        }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_size == 0, unlink(staged.path) == 0 else {
            throw .internalInvariant(stagedFileMessage)
        }
    }

    static func size(of url: URL) -> Int64 { PDFLimits.size(of: url) }
}
