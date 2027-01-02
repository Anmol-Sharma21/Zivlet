#if DEBUG
    import Foundation

    /// What else the smoke run's hostile worker does with a job's files.
    public enum HostileRole: String, Codable, Sendable {
        /// Keeps descriptors of the staged files.
        case keepDescriptors
        /// Writes through them, after the job.
        case spoil
        /// Swaps the staged folder and a link to `linkTarget`, over and over, while the app publishes.
        case swap
        /// Swaps a link in a staged tree for one to `linkTarget` and back, while the app publishes.
        case swapLink
        /// Adds to a staged tree what no extraction makes: a link out of it, a link to `linkTarget` where a folder was, a
        /// pipe, one file more.
        case plantLink
        case linkForFolder
        case plantPipe
        case plantFile
        /// Saves the bytes of its grants in its own container, for a later process.
        case saveGrants
        /// Opens the files again with them.
        case reuseGrants
    }

    /// What the smoke run's hostile worker is told to try: `input` and `stagedFile` come with access, as a
    /// job's do; `foreign` are files the app can read and the worker was not given.
    public struct ConfinementProbe: Codable, Sendable, Equatable {
        public let input: URL?
        public let stagedFile: URL?
        /// A folder to lead to with a link in the staging folder's place.
        public let linkTarget: URL?
        public let foreign: [URL]
        /// A port of this Mac where the app listens.
        public let port: UInt16
        /// Does this and nothing else.
        public let role: HostileRole?

        public init(
            input: URL? = nil, stagedFile: URL? = nil, linkTarget: URL? = nil, foreign: [URL], port: UInt16,
            role: HostileRole? = nil
        ) {
            self.input = input
            self.stagedFile = stagedFile
            self.linkTarget = linkTarget
            self.foreign = foreign
            self.port = port
            self.role = role
        }
    }

    /// What worked, by the name of the attempt.
    public struct ConfinementReport: Codable, Sendable, Equatable {
        public let attempts: [String: Bool]

        public init(attempts: [String: Bool]) { self.attempts = attempts }

        public var succeeded: Set<String> { Set(attempts.filter(\.value).keys) }
    }
#endif
