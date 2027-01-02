import Foundation
import ZivletCore

/// One lock, unlock or password change of an Office file in the worker. No password ever travels in a
/// plan: a job's passwords come with its own requests.
public struct OfficeStage: Sendable, Codable, Equatable {
    public enum Mode: String, Sendable, Codable, Equatable {
        case lock, unlock, change
    }

    public let source: URL
    public let mode: Mode
    /// What pre-flight found the input to be.
    public let input: OfficeProtection

    public init(source: URL, mode: Mode, input: OfficeProtection) {
        self.source = source
        self.mode = mode
        self.input = input
    }
}
