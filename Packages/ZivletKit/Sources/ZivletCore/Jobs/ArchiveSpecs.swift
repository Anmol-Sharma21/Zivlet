import Foundation

/// LOCK on any files: these files and folders go into one new ZIP with a password.
public struct ArchiveCreateJob: Sendable, Equatable, Codable {
    /// As many items as one archive takes; what is in the folders is counted by the archive's own limit.
    public static let memberCounts = 1...500

    public let id: JobID
    public let members: [URL]

    public init(id: JobID = JobID(), members: [URL]) {
        self.id = id
        self.members = members
    }
}

/// EXTRACT on one archive.
public struct ExtractSpec: Sendable, Hashable, Codable {
    /// Every archive Zivlet knows, and single compressed files.
    public static let formats = Set(FormatID.allCases.filter { FormatRegistry.standard.format($0).family == .archive })
    /// The most files one set may have; the worker has them open together, and a process gets 256.
    public static let maxVolumes = 200

    /// The further volumes of a RAR set, in order; the job's input is the first.
    public let volumes: [InputItem]

    public init(volumes: [InputItem] = []) { self.volumes = volumes }
}
