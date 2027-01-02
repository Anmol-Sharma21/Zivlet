import Foundation
import ZivletCore

/// What a ZIP's headers say without its password. Only files with something in them can be locked, so the counts of
/// locked ones are theirs: an empty file or a folder in a locked ZIP is as open as in any other.
public struct ArchiveFacts: Sendable, Equatable {
    /// Every entry: files, folders and links.
    public let entryCount: Int
    /// Files that are not empty.
    public let filledCount: Int
    /// How many of those need a password.
    public let encryptedCount: Int
    /// How many of these have the old, weak encryption (ZipCrypto).
    public let weakCount: Int

    public var isLocked: Bool { encryptedCount > 0 }

    public init(entryCount: Int, filledCount: Int, encryptedCount: Int, weakCount: Int) {
        self.entryCount = entryCount
        self.filledCount = filledCount
        self.encryptedCount = encryptedCount
        self.weakCount = weakCount
    }
}

/// Counts that cannot be true of one archive are refused.
extension ArchiveFacts: Codable {
    private enum CodingKeys: String, CodingKey {
        case entryCount, filledCount, encryptedCount, weakCount
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            entryCount: try c.decode(Int.self, forKey: .entryCount),
            filledCount: try c.decode(Int.self, forKey: .filledCount),
            encryptedCount: try c.decode(Int.self, forKey: .encryptedCount),
            weakCount: try c.decode(Int.self, forKey: .weakCount))
        guard 0 <= weakCount, weakCount <= encryptedCount, encryptedCount <= filledCount, filledCount <= entryCount
        else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: c.codingPath, debugDescription: "The counts of an archive do not fit together"))
        }
    }
}

/// One ZIP's facts, or why they could not be read.
public enum ArchiveInspection: Codable, Sendable, Equatable {
    case read(ArchiveFacts)
    case refused(JobError)
}

/// Makes one locked ZIP of files and folders, checked before it is returned; the worker's archive engine does it.
public protocol ArchiveCreating: Sendable {
    func create(_ job: ArchiveCreateJob, in workspace: JobWorkspace, context: ExecutionContext, secrets: JobSecrets?)
        async throws(JobError) -> StagedOutput
}

/// Reads what a ZIP is without its password; the worker's archive engine does it.
public protocol ArchiveInspecting: Sendable {
    func inspect(_ file: URL) async -> ArchiveInspection
}
