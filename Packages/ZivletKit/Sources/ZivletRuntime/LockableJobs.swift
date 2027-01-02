import Foundation
import ZivletCore

/// The jobs whose files may be locked; `ConversionService` in the app, a fake in tests. Secrets are
/// wiped by whoever runs the job.
public protocol LockableJobs: Sendable {
    func inspectLocks(_ files: [URL]) async -> [ProtectInspection]
    /// Starts a batch without waiting for its end.
    func convert(_ urls: [URL], to target: FormatID) async -> BatchID
    func convert(_ files: [URL], to target: FormatID, secrets: [URL: JobSecrets]) async -> [URL: JobState]
    func runPDFTool(_ files: [URL], spec: PDFToolSpec, secrets: [URL: JobSecrets]) async -> [URL: JobState]
}

extension ConversionService: LockableJobs {}
