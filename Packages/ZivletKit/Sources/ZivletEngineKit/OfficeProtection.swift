import Foundation
import ZivletCore

/// How a Word, Excel or PowerPoint file is protected, read without a password.
public enum OfficeProtection: String, Sendable, Codable, Equatable {
    /// A package without a password.
    case plain
    /// Office 2010's encryption and later, the only one Zivlet writes.
    case agile
    /// Office 2007's, which Zivlet opens and never writes.
    case standard
}

/// Reads how a file is protected. Only the worker has a real one: an untrusted file is never parsed in the app.
public protocol OfficeInspecting: Sendable {
    func inspect(_ url: URL) async -> Result<OfficeProtection, JobError>
}
