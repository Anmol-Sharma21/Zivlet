import Foundation
import ZivletCore
import ZivletEngineKit
import ZivletIPC

/// What the window of a PDF tool knows of a dropped file before its job runs, read without a password.
public enum PDFFileFacts: Sendable, Equatable {
    /// `hasFields` counts fields to fill in, not signature fields, which are `isSigned`.
    case read(pages: Int, hasFields: Bool, isSigned: Bool)
    /// It needs its password, and what is behind it is unknown.
    case locked
    case refused(JobError)

    package init(_ inspection: PDFInspection) {
        switch inspection {
        case .refused(let error): self = .refused(error)
        case .read(let facts) where facts.encryption == .publicKey || facts.encryption == .unknown:
            self = .refused(.unsupportedEncryption)
        case .read(let facts) where facts.isShut: self = .locked
        case .read(let facts) where !(0...Int(PDFLimits.maxStructuralPages)).contains(facts.pageCount):
            self = .refused(.internalInvariant("The worker counted pages no PDF it opens can have."))
        case .read(let facts):
            self = .read(
                pages: facts.pageCount, hasFields: facts.fieldCount > facts.signatureFieldCount,
                isSigned: facts.signatureFieldCount > 0)
        }
    }
}

extension ConversionService {
    /// Each PDF's facts, in order; one file that cannot be read does not spoil the others' answers.
    public func pdfFacts(_ files: [URL]) async -> [PDFFileFacts] {
        await LockReading.answers(for: files, refused: PDFInspection.refused) { await self.inspectPDFs($0) }
            .map(PDFFileFacts.init)
    }
}
