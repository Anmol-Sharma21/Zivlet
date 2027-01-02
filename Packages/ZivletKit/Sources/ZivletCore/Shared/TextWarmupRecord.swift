import Foundation

/// What text recognition was last warmed for: the OS build, the ordered language identifiers (`hi-Deva`,
/// `en-Latn`) and the place that holds the prepared model. Stored by the settings, compared by `WarmupState`.
public struct TextWarmupRecord: Codable, Sendable, Equatable {
    public let osBuild: String
    public let languages: [String]
    /// The worker's cache, which macOS keeps the model in. None in a record from before the worker had its own
    /// container.
    public let modelStore: UUID?

    public init(osBuild: String, languages: [String], modelStore: UUID? = nil) {
        self.osBuild = osBuild
        self.languages = languages
        self.modelStore = modelStore
    }
}
