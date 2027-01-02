import Foundation
import ZivletCore

/// What a finished batch's Retry runs again. Each goes through its password flow, so that a locked file never runs
/// again without its password.
public enum BatchRetry: Sendable, Equatable {
    case conversion(ConversionRetry)
    case protect(ProtectRetry)
    case tool(PDFToolRetry)
    /// EXTRACT's failed archives, with every part of a set.
    case extract([URL])
}

/// A conversion batch's Retry: its failed files and where they were going.
public struct ConversionRetry: Sendable, Equatable {
    public let files: [URL]
    public let target: FormatID

    public init(files: [URL], target: FormatID) {
        self.files = files
        self.target = target
    }
}

/// A protect batch's Retry: its failed files and the mode they were in.
public struct ProtectRetry: Sendable, Equatable {
    public let files: [URL]
    public let mode: ProtectSpec.Mode
    /// For a lock of any files: what each failed archive is made of. Empty for every other batch.
    public let archives: [[URL]]

    public init(files: [URL], mode: ProtectSpec.Mode, archives: [[URL]] = []) {
        self.files = files
        self.mode = mode
        self.archives = archives
    }
}

/// A PDF tool batch's Retry: its failed files, or every file of a merge in its order, and the tool.
public struct PDFToolRetry: Sendable, Equatable {
    public let files: [URL]
    public let spec: PDFToolSpec

    public init(files: [URL], spec: PDFToolSpec) {
        self.files = files
        self.spec = spec
    }
}

extension ConversionService {
    /// What to run again for a finished batch; nil when nothing failed, when it was taken already, or when the batch
    /// is no longer remembered.
    public func takeRetry(of batch: BatchID) -> BatchRetry? {
        guard let index = retryable.firstIndex(where: { $0.batch == batch }) else { return nil }
        return retryable.remove(at: index).retry
    }

    /// `takeRetry` for a caller that knows the batch was a conversion.
    public func conversionRetry(_ batch: BatchID) -> ConversionRetry? {
        guard case .conversion(let retry) = retryable.first(where: { $0.batch == batch })?.retry else { return nil }
        _ = takeRetry(of: batch)
        return retry
    }

    /// `takeRetry` for a caller that knows the batch was LOCK · UNLOCK's.
    public func protectRetry(_ batch: BatchID) -> ProtectRetry? {
        guard case .protect(let retry) = retryable.first(where: { $0.batch == batch })?.retry else { return nil }
        _ = takeRetry(of: batch)
        return retry
    }

    /// `takeRetry` for a caller that knows the batch was EXTRACT's.
    public func extractRetry(_ batch: BatchID) -> [URL]? {
        guard case .extract(let files) = retryable.first(where: { $0.batch == batch })?.retry else { return nil }
        _ = takeRetry(of: batch)
        return files
    }

    func remember(_ snapshot: BatchSnapshot) {
        let merged = mergeFiles.removeValue(forKey: snapshot.batch)
        let members = members.removeValue(forKey: snapshot.batch) ?? [:]
        guard !snapshot.isAskedAgain else { return }
        let items = snapshot.items.filter { item in
            guard case .failed(let error) = item.state else { return false }
            return error != .alreadyOptimal
        }
        let failed = items.compactMap { $0.source?.url }
        guard !failed.isEmpty else { return }
        let retry: BatchRetry =
            if snapshot.isExtraction {
                .extract(
                    items.flatMap { item in item.job.flatMap { members[$0] } ?? item.source.map { [$0.url] } ?? [] })
            } else if let mode = snapshot.protect {
                .protect(
                    ProtectRetry(
                        files: failed, mode: mode, archives: items.compactMap { $0.job.flatMap { members[$0] } }))
            } else if let spec = snapshot.tool {
                .tool(PDFToolRetry(files: merged ?? failed, spec: spec))
            } else {
                .conversion(ConversionRetry(files: failed, target: snapshot.target))
            }
        retryable = Array(([(snapshot.batch, retry)] + retryable).prefix(Self.retryLimit))
    }
}
