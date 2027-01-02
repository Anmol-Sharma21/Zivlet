import EngineVision
import Foundation
import ZivletCore
import ZivletEngineKit
import ZivletIPC

/// Copy Text in the worker: each input is read as a PDF (`PDFTextSource`) or an image
/// (`ImageTextSource`), the pages are combined by `TextAssembly`, and progress is the share of inputs done (a PDF's
/// pages split its share). A file that cannot be read is skipped and named (`SkippedFile`), and the others are kept;
/// a cancel, or an error that is not about one file, stops the job. Cancellation is checked between files and inside
/// each source.
public struct TextReader: Sendable {
    /// Looks at each PDF before PDFKit does (`isLockedForOthers`); the worker's service sets its own.
    var inspector: PreflightReader?
    let recognizer: any TextRecognizing
    let capabilities: @Sendable () -> VisionCapabilities
    let maximumPixels: Int
    let watchdog: PDFWatchdog

    public init(
        recognizer: any TextRecognizing = VisionTextRecognizer(),
        capabilities: @escaping @Sendable () -> VisionCapabilities = { VisionCapabilities.current },
        maximumPixels: Int = ImageTextSource.maximumHeaderPixels, watchdog: PDFWatchdog = .off
    ) {
        self.watchdog = watchdog
        self.recognizer = recognizer
        self.capabilities = capabilities
        self.maximumPixels = maximumPixels
    }

    /// `secrets` opens locked PDFs among the inputs; the caller wipes them after the job.
    public func read(
        _ job: TextJob, secrets: JobSecrets? = nil, progress: @escaping @Sendable (Double) -> Void
    ) async throws(TextError) -> RecognizedText {
        var files: [FileText] = []
        var skipped: [SkippedFile] = []
        let count = Double(job.inputs.count)
        for (index, url) in job.inputs.enumerated() {
            if Task.isCancelled { throw .cancelled }
            let share: @Sendable (Double) -> Void = { part in progress((Double(index) + part) / count) }
            let name = url.lastPathComponent
            do throws(TextError) {
                if await isLockedForOthers(url) { throw TextError.unsupportedEncryption }
                let read = try await pages(of: url, job: job, password: secrets?.input, share: share)
                files.append(FileText(name: name, pages: read))
                if !ImageTextSource.isPDF(url) { share(1) }
            } catch {
                guard error.isPerFile else { throw error }
                files.append(FileText(name: name, pages: []))
                skipped.append(SkippedFile(name: name, error: error))
                share(1)
            }
        }
        return TextAssembly.combine(files, skipped: skipped)
    }

    private func pages(
        of url: URL, job: TextJob, password: JobSecret?, share: @escaping @Sendable (Double) -> Void
    ) async throws(TextError) -> [RecognizedPage] {
        if ImageTextSource.isPDF(url) {
            return try await PDFTextSource.read(
                url, recognizer: recognizer, languages: job.languages, password: password,
                watchdog: watchdog, progress: share)
        }
        return [
            try await ImageTextSource.read(
                url, recognizer: recognizer, languages: job.languages, maximumPixels: maximumPixels)
        ]
    }

    /// The one-time warm-up.
    public func warmUp(_ languages: [LanguageTag]) async throws(TextError) {
        try await VisionWarmup.run(recognizer: recognizer, languages: languages)
    }

    public var currentCapabilities: VisionCapabilities { capabilities() }
}
