/// The files one request may touch, as the sandboxed worker gets them: bookmark data, which carries a
/// short-lived grant of its own for the process that resolves it. `reads` are made by the grants helper, so they
/// allow reading only; `writes` are the job's own folders, made by the app or the tool.
public struct WorkerAccess: Codable, Sendable, Equatable {
    public static let none = WorkerAccess()

    public let reads: [FileGrant]
    public let writes: [FileGrant]
    /// The user's own temporary folder when one of `writes` is in it. The worker's sandbox names another.
    public let temporaryFolder: String?

    public init(reads: [FileGrant] = [], writes: [FileGrant] = [], temporaryFolder: String? = nil) {
        self.reads = reads
        self.writes = writes
        self.temporaryFolder = temporaryFolder
    }
}

/// What travels to the worker: a request with the access it needs.
public struct WorkerCall: Codable, Sendable, Equatable {
    public let request: WorkerRequest
    public let access: WorkerAccess

    public init(_ request: WorkerRequest, access: WorkerAccess = .none) {
        self.request = request
        self.access = access
    }
}
