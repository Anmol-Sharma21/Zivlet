import Foundation

/// Progress of one job. `fraction == nil` means indeterminate (unknown duration); then
/// `bytesWritten` is what the HUD shows. Invariants: a fraction is finite and in 0...1 (clamped; non-finite becomes
/// indeterminate), `0 <= stage < stageCount`, and bytes and ETA are never negative (dropped otherwise).
public struct JobProgress: Sendable, Equatable, Codable {
    public let fraction: Double?
    public let stage: Int
    public let stageCount: Int
    public let bytesWritten: Int64?
    public let eta: Duration?

    public init(
        fraction: Double?, stage: Int = 0, stageCount: Int = 1, bytesWritten: Int64? = nil, eta: Duration? = nil
    ) {
        if let fraction, fraction.isFinite {
            self.fraction = min(1, max(0, fraction))
        } else {
            self.fraction = nil
        }
        self.stageCount = max(1, stageCount)
        self.stage = (0..<self.stageCount).contains(stage) ? stage : 0
        self.bytesWritten = bytesWritten.flatMap { $0 >= 0 ? $0 : nil }
        self.eta = eta.flatMap { $0 >= .zero ? $0 : nil }
    }

    /// The worker's progress arrives this way, so it is held to the same invariants.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            fraction: try c.decodeIfPresent(Double.self, forKey: .fraction),
            stage: try c.decode(Int.self, forKey: .stage), stageCount: try c.decode(Int.self, forKey: .stageCount),
            bytesWritten: try c.decodeIfPresent(Int64.self, forKey: .bytesWritten),
            eta: try c.decodeIfPresent(Duration.self, forKey: .eta))
    }
}

/// A published output file, or folder of files (`itemCount`). `fileID` (inode), `byteCount` and `modified` are read at publish time, so Undo trashes
/// only the file Zivlet wrote.
public struct PublishedOutput: Sendable, Equatable, Codable {
    public let url: URL
    public let format: FormatID
    public let byteCount: Int64
    public let fileID: UInt64
    public let modified: Date
    /// How many files the folder at `url` holds; nil when `url` is a file. For a folder `byteCount` is the
    /// sum of its files and `modified` the latest date among them.
    public let itemCount: Int?
    /// A digest of every item of a published folder, for Undo (`FileStamp.contents`); nil for a file.
    public let contents: String?
    /// What an extraction left out of the folder; nil for every other job.
    public let skipped: SkippedItems?

    public init(
        url: URL, format: FormatID, byteCount: Int64, fileID: UInt64, modified: Date, itemCount: Int? = nil,
        contents: String? = nil, skipped: SkippedItems? = nil
    ) {
        self.url = url
        self.format = format
        self.byteCount = byteCount
        self.fileID = fileID
        self.modified = modified
        self.itemCount = itemCount
        self.contents = contents
        self.skipped = skipped
    }
}

/// Lifecycle of one job: queued → preparing (probe + plan) → running → verifying → publishing → outcome.
/// `retrying`: the worker crashed during the job, which runs once more from the start.
public enum JobState: Sendable, Equatable, Codable {
    case queued, preparing, retrying
    case running(JobProgress)
    case verifying, publishing
    case succeeded(PublishedOutput)
    case failed(JobError)
    case cancelled

    /// The output of a succeeded job.
    public var published: PublishedOutput? {
        guard case .succeeded(let output) = self else { return nil }
        return output
    }

    public var isTerminal: Bool {
        switch self {
        case .succeeded, .failed, .cancelled: true
        default: false
        }
    }
}
