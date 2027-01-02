import Foundation
import ZivletCore

/// One archive made from another in the worker: entries go across one by one, in memory. No password ever
/// travels in a plan: a job's passwords come with its own requests.
public struct ArchiveStage: Sendable, Codable, Equatable {
    public enum Work: Sendable, Codable, Equatable {
        /// The same contents in the plan's output format, with no password.
        case convert
        /// The same ZIP with a password, without one, or with another.
        case lock(ZipCipher)
        case unlock
        case change(ZipCipher)
        /// The contents as files, into the job's staged folder. `published` is the longest path that folder may get, which
        /// only counts towards the limit on paths.
        case extract(published: URL)

        /// LOCK · UNLOCK's work, which reads and gives passwords; every other only opens the source.
        public var setsPasswords: Bool {
            switch self {
            case .lock, .unlock, .change: true
            case .convert, .extract: false
            }
        }
    }

    public let source: URL
    public let sourceFormat: FormatID
    public let work: Work
    /// The further volumes of a RAR set, in order.
    public let volumes: [URL]

    public init(source: URL, sourceFormat: FormatID, work: Work, volumes: [URL] = []) {
        self.source = source
        self.sourceFormat = sourceFormat
        self.work = work
        self.volumes = volumes
    }
}
