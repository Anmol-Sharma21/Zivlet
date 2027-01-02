/// What the app and the tool ask the grants helper: a read-only grant for each of these files and folders.
public struct ReadGrantRequest: Codable, Sendable, Equatable {
    /// The worker takes at most 500 inputs in a request.
    public static let maximumPaths = 1_000

    public let paths: [String]

    public init(paths: [String]) { self.paths = paths }
}

/// The helper's answer, in the order asked; nil for what it could not read.
public struct ReadGrantReply: Codable, Sendable, Equatable {
    public let grants: [FileGrant?]

    public init(grants: [FileGrant?]) { self.grants = grants }
}
