import Foundation

/// The kinds of file LOCK · UNLOCK treats alike: one way to lock, one set of rules for the password.
public enum ProtectFamily: String, Sendable, Hashable, Codable, CaseIterable {
    case pdf, office, zip

    /// The family a format belongs to; nil for a format that cannot be locked in place.
    public init?(format: FormatID) {
        switch format {
        case .pdf: self = .pdf
        case .docx, .xlsx, .pptx: self = .office
        case .zip: self = .zip
        default: return nil
        }
    }

    /// The family a file's name says it belongs to.
    public init?(file: URL) {
        guard let format = FormatRegistry.standard.formatID(fileName: file.lastPathComponent) else { return nil }
        self.init(format: format)
    }
}
