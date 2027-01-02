import Foundation
import ZivletCore
import ZivletEngineKit
import ZivletIPC
import os

/// Write access to a job's staging folder, and to its private folder when it has one. A bookmark follows a
/// link, and a taken-over worker may put one in its folder's place. So this is made once, for folders the app has just
/// made and no worker has had, and is used for every step of the job.
struct StagingGrant: Sendable, Equatable {
    let folders: [FileGrant]
    /// Where the private folder is, for the worker, whose own temporary folder is another.
    let temporaryFolder: String?

    init(for stagedFile: URL, keepsInput: Bool) throws(JobError) {
        let staging = try Self.grantToWrite(stagedFile.deletingLastPathComponent())
        guard keepsInput, let away = try PrivateInput.makeAwayFolder(for: stagedFile) else {
            folders = [staging]
            temporaryFolder = nil
            return
        }
        folders = [staging, try Self.grantToWrite(away)]
        temporaryFolder = away.deletingLastPathComponent().path
    }

    /// A plain bookmark carries a grant with its maker's own rights, until the last process that uses it ends.
    private static func grantToWrite(_ folder: URL) throws(JobError) -> FileGrant {
        do {
            return try FileGrant(for: folder)
        } catch {
            let code = (error as NSError).code
            WorkerAccessProvider.logger.error("No grant for a staging folder: \(code, privacy: .public)")
            throw .workerAccessDenied
        }
    }
}
