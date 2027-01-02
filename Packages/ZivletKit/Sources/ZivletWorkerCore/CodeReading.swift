import EngineVision
import Foundation
import ZivletCore
import ZivletEngineKit
import ZivletIPC

/// Read QR in the worker: each input is read by `CodeReader`; a file that cannot be read comes
/// back with its error and the others are still read; a cancel, or an error that is not about one file, stops the
/// job. Progress is the share of files done. Cancellation is checked between files and inside the reader.
public struct CodeReading: Sendable {
    /// Looks at each PDF before PDFKit does (`isLockedForOthers`); the worker's service sets its own.
    var inspector: PreflightReader?
    let reader: CodeReader

    public init(reader: CodeReader = CodeReader()) {
        self.reader = reader
    }

    /// Reads PDF pages under `watchdog`.
    public init(watchdog: PDFWatchdog) {
        self.init(reader: CodeReader(watchdog: watchdog))
    }

    /// `secrets` opens locked PDFs among the inputs; the caller wipes them after the job.
    public func read(
        _ job: CodeJob, secrets: JobSecrets? = nil, progress: @escaping @Sendable (Double) -> Void
    ) async throws(CodeError) -> [FileCodes] {
        var files: [FileCodes] = []
        for (index, url) in job.inputs.enumerated() {
            if Task.isCancelled { throw .cancelled }
            do throws(CodeError) {
                if await isLockedForOthers(url) { throw CodeError.unsupportedEncryption }
                files.append(
                    FileCodes(
                        name: url.lastPathComponent,
                        codes: try await reader.read(url, pageLimit: job.pageLimit, password: secrets?.input)))
            } catch {
                guard error.isPerFile else { throw error }
                files.append(FileCodes(name: url.lastPathComponent, error: error))
            }
            progress(Double(index + 1) / Double(job.inputs.count))
        }
        return files
    }
}
