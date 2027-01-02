import ZivletCore
import ZivletEngineKit
import ZivletIPC

/// What a dropped file is to LOCK · UNLOCK and to a conversion, whatever its family: open, locked, or
/// not readable. Read without a password.
public enum ProtectInspection: Sendable, Equatable {
    case plain
    /// `restrictionsOnly`: the file opens without a password but does not allow everything (PDFs only).
    case locked(restrictionsOnly: Bool)
    case refused(JobError)

    public init(_ inspection: PDFInspection) {
        switch inspection {
        case .read(let facts) where facts.encryption == .none: self = .plain
        case .read(let facts): self = .locked(restrictionsOnly: facts.opensWithoutPassword)
        case .refused(let error): self = .refused(error)
        }
    }

    /// One locked file makes the whole ZIP a locked one.
    public init(_ inspection: ArchiveInspection) {
        switch inspection {
        case .read(let facts): self = facts.isLocked ? .locked(restrictionsOnly: false) : .plain
        case .refused(let error): self = .refused(error)
        }
    }
}
