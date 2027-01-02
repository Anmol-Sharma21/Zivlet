import Foundation
import ZivletCore

/// Where a job may write: one hidden staged file in the destination folder, claimed exclusively by the
/// runtime before planning. Engines never write anywhere else.
public struct JobWorkspace: Sendable, Equatable, Codable {
    /// `<destination>/.zivlet-<job>/staged.<ext>`: the staging folder's prefix and the staged file's stem,
    /// shared by the runtime that claims them and the worker that checks them.
    public static let stagingFolderPrefix = ".zivlet-"
    public static let stagedFileStem = "staged"

    public let job: JobID
    public let stagedFile: URL

    public init(job: JobID, stagedFile: URL) {
        self.job = job
        self.stagedFile = stagedFile
    }

    /// Where a job that writes several files puts them: the staged file's path without its extension. It
    /// does not exist until `StagedFolder.make`.
    public var stagedFolder: URL { Self.stagedFolder(of: stagedFile) }

    static func stagedFolder(of stagedFile: URL) -> URL {
        stagedFile.deletingLastPathComponent().appending(path: stagedFileStem, directoryHint: .isDirectory)
    }
}

/// The finished staged file, or folder of files, before verification and publication.
public struct StagedOutput: Sendable, Equatable, Codable {
    public let format: FormatID
    public let url: URL
    public let byteCount: Int64
    /// Plan notes the run took back: what it found differs from what the plan expected (an alpha channel with no
    /// transparent pixel had nothing to flatten).
    public let withdrawnNotes: [PlanNote]
    /// Notes only the run could make.
    public let foundNotes: [PlanNote]
    /// How many files `url` holds when it is the workspace's staged folder; nil when it is a file.
    public let itemCount: Int?
    /// The staged folder holds folders too (an extraction); `itemCount` then counts files and folders.
    public let isTree: Bool
    /// The one item at the top of a tree that is published instead of the whole folder; nil publishes the folder.
    public let publishedItem: String?
    /// What an extraction left out, for the result card; nil for every other job.
    public let skipped: SkippedItems?

    public init(
        format: FormatID, url: URL, byteCount: Int64, withdrawnNotes: [PlanNote] = [], foundNotes: [PlanNote] = [],
        itemCount: Int? = nil, isTree: Bool = false, publishedItem: String? = nil, skipped: SkippedItems? = nil
    ) {
        self.format = format
        self.url = url
        self.byteCount = byteCount
        self.withdrawnNotes = withdrawnNotes
        self.foundNotes = foundNotes
        self.itemCount = itemCount
        self.isTree = isTree
        self.publishedItem = publishedItem
        self.skipped = skipped
    }

    private enum CodingKeys: String, CodingKey {
        case format, url, byteCount, withdrawnNotes, foundNotes, itemCount, isTree, publishedItem, skipped
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            format: try c.decode(FormatID.self, forKey: .format), url: try c.decode(URL.self, forKey: .url),
            byteCount: try c.decode(Int64.self, forKey: .byteCount),
            withdrawnNotes: try c.decodeIfPresent([PlanNote].self, forKey: .withdrawnNotes) ?? [],
            foundNotes: try c.decodeIfPresent([PlanNote].self, forKey: .foundNotes) ?? [],
            itemCount: try c.decodeIfPresent(Int.self, forKey: .itemCount),
            isTree: try c.decodeIfPresent(Bool.self, forKey: .isTree) ?? false,
            publishedItem: try c.decodeIfPresent(String.self, forKey: .publishedItem),
            skipped: try c.decodeIfPresent(SkippedItems.self, forKey: .skipped))
    }
}

/// What `execute` may report back besides its result: progress, and each child process it spawns (the runtime
/// records the PID so the orphan reaper can stop it after a crash).
public struct ExecutionContext: Sendable {
    public let progress: ProgressSink
    public let spawned: @Sendable (Int32) -> Void
    /// Bytes the output may reach before the volume is too full (free space minus the reserve); nil when unknown.
    /// Helpers that can stop themselves at a size (ffmpeg `-fs`) are given it, so hostile input cannot fill the disk.
    public let outputByteLimit: Int64?

    public init(
        progress: ProgressSink = .discard, spawned: @escaping @Sendable (Int32) -> Void = { _ in },
        outputByteLimit: Int64? = nil
    ) {
        self.progress = progress
        self.spawned = spawned
        self.outputByteLimit = outputByteLimit
    }
}

/// Whether a catalog route can run on this machine. `unavailable` names what is missing, for example
/// `["libvorbis"]`, so Settings and the result card can say why.
public enum RouteAvailability: Sendable, Equatable, Codable {
    case available
    case unavailable([String])

    public var isAvailable: Bool { self == .available }
}

/// One conversion engine: probe and plan in `prepare` (the plan step itself is pure and
/// golden-tested inside each engine), run in `execute`, check the staged file in `verify`.
/// Every failure is a `JobError`.
public protocol Engine: Sendable {
    var id: EngineID { get }

    /// The engine's family of pairs (for example audio/video/GIF for media), whether or not it can run them here.
    func handles(_ pair: ConversionPair) -> Bool

    /// Capability gate for a handled pair. May probe the engine once; results are cached.
    func availability(of pair: ConversionPair) async -> RouteAvailability

    /// Probes the input and returns a plan that writes `workspace.stagedFile`.
    func prepare(_ request: JobRequest, workspace: JobWorkspace) async throws(JobError) -> ExecutionPlan

    func execute(_ plan: ExecutionPlan, context: ExecutionContext) async throws(JobError) -> StagedOutput

    /// Re-opens the staged file and checks it against the plan.
    func verify(_ output: StagedOutput, plan: ExecutionPlan) async throws(JobError)

    /// The same steps with the job's passwords: a protect job's engine reads them; every other engine
    /// takes the defaults below, which ignore them (no other job has any).
    func prepare(_ request: JobRequest, workspace: JobWorkspace, secrets: JobSecrets?) async throws(JobError)
        -> ExecutionPlan
    func execute(_ plan: ExecutionPlan, context: ExecutionContext, secrets: JobSecrets?) async throws(JobError)
        -> StagedOutput
    func verify(_ output: StagedOutput, plan: ExecutionPlan, secrets: JobSecrets?) async throws(JobError)
}

extension Engine {
    public func prepare(_ request: JobRequest, workspace: JobWorkspace, secrets: JobSecrets?) async throws(JobError)
        -> ExecutionPlan
    {
        try await prepare(request, workspace: workspace)
    }

    public func execute(_ plan: ExecutionPlan, context: ExecutionContext, secrets: JobSecrets?) async throws(JobError)
        -> StagedOutput
    {
        try await execute(plan, context: context)
    }

    public func verify(_ output: StagedOutput, plan: ExecutionPlan, secrets: JobSecrets?) async throws(JobError) {
        try await verify(output, plan: plan)
    }
}

extension ConversionPair {
    /// The engine key of LOCK · UNLOCK's jobs: a PDF in, a PDF out. It is not a conversion, so the
    /// conversion catalog does not list it; the worker reports it among the PDF engine's routes.
    public static let protectPDF = ConversionPair(source: .pdf, target: .pdf)
    /// The same for Word, Excel and PowerPoint files, each of which stays what it is.
    public static let protectOffice: Set<ConversionPair> = Set(
        [FormatID.docx, .xlsx, .pptx].map { ConversionPair(source: $0, target: $0) })

    /// What the PDF engine converts a PDF to, for the worker that hosts it and the app, which
    /// offers it without starting the worker.
    public static let convertedFromPDF: Set<ConversionPair> = Set(
        [FormatID.jpg, .png, .txt, .md].map { ConversionPair(source: .pdf, target: $0) })

    /// The same for a ZIP, which the archive engine locks.
    public static let protectZIP = ConversionPair(source: .zip, target: .zip)

    /// EXTRACT's jobs: each kind of archive on both sides, as its output is no format.
    public static let extractions = Set(ExtractSpec.formats.map { ConversionPair(source: $0, target: $0) })

    /// What the archive engine converts between: the app names its routes without starting the worker.
    public static let archives: Set<ConversionPair> = Set(
        [(FormatID.zip, [FormatID.tar, .gz]), (.tar, [.zip, .gz]), (.gz, [.zip, .tar]), (.rar, [.zip, .tar, .gz])]
            .flatMap { source, targets in targets.map { ConversionPair(source: source, target: $0) } })
}
