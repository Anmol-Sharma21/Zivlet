import Foundation
import ZivletCore
import ZivletEngineKit
import ZivletIPC
import os

/// Makes read-only grants: the grants helper in the app, a stand-in in tests.
protocol ReadGranting: Sendable {
    /// One grant for each path, in order; nil for what can't be read.
    func grants(for paths: [String]) async throws(JobError) -> [FileGrant?]
}

/// Gives each request the access it needs in the sandboxed worker, and nothing else. Without it the request
/// is not sent: there is no other way to read the file.
struct WorkerAccessProvider: Sendable {
    static let logger = Logger(subsystem: "app.zivlet.Zivlet", category: "scheduler")

    let readGrants: any ReadGranting
    let ledger = WorkerAccessLedger()

    func call(for request: WorkerRequest) async throws(JobError) -> WorkerCall {
        let needed = try ledger.access(for: request)
        let reads = try await reads(needed.reads)
        guard let stagedFile = needed.stagedFile else {
            return WorkerCall(request, access: WorkerAccess(reads: reads))
        }
        let grant = try grant(for: stagedFile, request: request, keepsInput: needed.keepsInput)
        return WorkerCall(
            request, access: WorkerAccess(reads: reads, writes: grant.folders, temporaryFolder: grant.temporaryFolder))
    }

    /// Made when the job is prepared, and the same one for each later step. A new archive has only the one.
    private func grant(for stagedFile: URL, request: WorkerRequest, keepsInput: Bool) throws(JobError) -> StagingGrant {
        switch request {
        case .prepare:
            let grant = try StagingGrant(for: stagedFile, keepsInput: keepsInput)
            ledger.keep(grant, for: stagedFile)
            return grant
        case .createArchive: return try StagingGrant(for: stagedFile, keepsInput: keepsInput)
        #if DEBUG
            case .probeConfinementForTesting: return try StagingGrant(for: stagedFile, keepsInput: false)
        #endif
        default:
            guard let grant = ledger.grant(for: stagedFile) else { throw .workerAccessDenied }
            return grant
        }
    }

    /// A file that is gone, or that this app can't read either, gets no grant: the worker reports it as it always did,
    /// beside the answers for the others. One the app can read but the worker would not is an error of its own.
    private func reads(_ files: [URL]) async throws(JobError) -> [FileGrant] {
        guard !files.isEmpty else { return [] }
        let paths = files.map(\.path).reduce(into: (seen: Set<String>(), list: [String]())) { result, path in
            if result.seen.insert(path).inserted { result.list.append(path) }
        }.list
        let grants = try await readGrants.grants(for: paths)
        guard grants.count == paths.count else { throw .workerAccessDenied }
        for (path, grant) in zip(paths, grants) where grant == nil && access(path, R_OK) == 0 {
            Self.logger.error("No read grant for a file the app can read")
            throw .workerAccessDenied
        }
        return grants.compactMap { $0 }
    }
}
