import Darwin
import EngineVision
import Foundation
import PDFKit
import ZivletCore
import ZivletEngineKit

/// PDF to TXT and MD: Copy Text's reading of the pages, so a scan is recognised on this Mac
/// and a page with a usable text layer is not drawn at all.
extension PDFEngine {
    func textPlan(
        _ request: JobRequest, workspace: JobWorkspace, secrets: JobSecrets?
    ) throws(JobError) -> ExecutionPlan {
        let (source, target) = (request.input.url, request.target)
        let readable = try openToRead(source, secrets, staged: workspace.stagedFile)
        defer { readable.discard() }
        let document = try document(readable)
        try Self.checkPages(of: document)
        let stage = PDFTextStage(
            source: source, target: target, pageCount: document.pageCount, languages: request.recognitionLanguages)
        do {
            return try ExecutionPlan(
                engine: .pdf, stages: [.pdfText(stage)], stageWeights: [1], lanes: [.vision],
                outputFormat: target, stagedFile: workspace.stagedFile,
                notes: readable.wasProtected ? [.passwordRemoved] : [])
        } catch {
            throw .internalInvariant(Self.planMessage)
        }
    }

    /// The pages are read on the caller's task, as Copy Text reads them: a recognition is asynchronous and may take
    /// minutes the first time. Opening and writing block, so they leave it.
    func text(
        _ stage: PDFTextStage, staged: URL, secrets: JobSecrets?, context: ExecutionContext
    ) async throws(JobError) -> StagedOutput {
        let engine = self
        let readable = try await BlockingWork.run { _ throws(JobError) in
            try engine.openToRead(stage.source, secrets, staged: staged)
        }
        defer { readable.discard() }
        let pages = try await read(stage, readable, context)
        return try await BlockingWork.run { flag throws(JobError) in
            let run = Run(staged: staged, secrets: nil, context: context, flag: flag)
            return try Self.write(pages, stage.target, run)
        }
    }

    private func read(
        _ stage: PDFTextStage, _ readable: ReadablePDF, _ context: ExecutionContext
    ) async throws(JobError) -> [String] {
        let tags = stage.languages.compactMap(LanguageTag.init(identifier:))
        do throws(TextError) {
            let pages = try await PDFTextSource.read(
                readable.url, recognizer: recognizer, languages: tags.isEmpty ? [.english] : tags,
                password: readable.password, watchdog: watchdog
            ) { context.progress.report($0) }
            guard pages.count == stage.pageCount else { throw .unreadable }
            return pages.map(\.text)
        } catch {
            throw Self.jobError(error)
        }
    }

    private static func write(_ pages: [String], _ target: FormatID, _ run: Run) throws(JobError) -> StagedOutput {
        let text = target == .md ? PDFTextLayout.markdown(pages) : PDFTextLayout.plain(pages)
        guard !text.isEmpty else { throw .noTextFound }
        let data = Data(text.utf8)
        try run.checkRoom(for: Int64(data.count))
        try run.checkCancelled()
        try releaseClaim(run.staged)
        do throws(JobError) {
            try StagedData.write(data, to: try StagedData.create(run.staged))
        } catch {
            unlink(run.staged.path)
            throw error
        }
        return StagedOutput(format: target, url: run.staged, byteCount: Int64(data.count))
    }

    /// Copy Text's errors as a job's.
    private static func jobError(_ error: TextError) -> JobError {
        switch error {
        case .cancelled: .cancelled
        case .recognitionFailed: .recognitionFailed
        case .unavailable: .recognitionUnavailable
        case .unreadable: .unsupportedInput(.pdfDamaged)
        case .copyingNotAllowed: .permissionNeeded(.extract, input: 0)
        case .pdfLocked: .passwordRequired
        case .tooManyPages: .unsupportedInput(.tooManyPages)
        case .tooLarge: .unsupportedInput(.pdfTooLarge)
        case .unsupportedEncryption: .unsupportedEncryption
        case .engineCrashedOnInput, .tooManyFiles: .internalInvariant(planMessage)
        }
    }

    /// The file holds text that any program can read.
    func verify(_ output: StagedOutput, _ stage: PDFTextStage) throws(JobError) {
        guard output.itemCount == nil, let data = try? Data(contentsOf: output.url), !data.isEmpty,
            String(data: data, encoding: .utf8) != nil
        else { throw .verificationFailed(Self.textMessage) }
    }
}
