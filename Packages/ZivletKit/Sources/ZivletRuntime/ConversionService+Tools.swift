import Foundation
import ZivletCore

extension ConversionService {
    /// A PDF tool's jobs, shown as one batch: one per file for Split and Compress, and for Merge one job
    /// of all the files in order, whose end is the first file's. Returns each file's final state. The passwords reach
    /// their own job only, and are wiped as in `protect`.
    public func runPDFTool(
        _ files: [URL], spec: PDFToolSpec, secrets: [URL: JobSecrets]
    ) async -> [URL: JobState] {
        listen()
        let plan = factory.pdfToolRequests(for: files, spec: spec)
        let snapshot = BatchSnapshot(batch: BatchID(), target: .pdf, plan: plan, tool: spec)
        if case .merge = spec { mergeFiles[snapshot.batch] = files }
        return await runToEnd(plan, as: snapshot, secrets: secrets)
    }
}
