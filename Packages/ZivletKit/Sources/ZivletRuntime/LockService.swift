import Darwin
import Foundation
import ZivletCore
import ZivletEngineKit
import os

/// Makes one locked ZIP of any files and folders. It is a service of its own, as Copy Text's is, since a
/// folder or an unknown type is no job's input; staging, the record for a crash, the free-space rule and publication are
/// those of every other job. The worker does the work: with none, nothing is locked. A crash is retried once, with the
/// worker to itself; a second one blames the items.
public struct LockService: Sendable {
    static let logger = Logger(subsystem: "app.zivlet.Zivlet", category: "scheduler")
    private static let attempts = 2

    private let selection: WorkerSelection
    private let publisher: Publisher
    private let records: JobRecordStore?
    private let freeSpace: any FreeSpaceReading
    private let namer = OutputNamer()

    public init(
        selection: WorkerSelection, publisher: Publisher = Publisher(), records: JobRecordStore? = JobRecordStore(),
        freeSpace: any FreeSpaceReading = VolumeFreeSpace()
    ) {
        self.selection = selection
        self.publisher = publisher
        self.records = records
        self.freeSpace = freeSpace
    }

    /// Runs one job to its final state; `report` hears the states before that one, in order.
    @concurrent func lock(
        _ members: [URL], as job: JobID, in destination: URL, secrets: JobSecrets,
        leftBehind: @escaping @Sendable (URL) async -> Void = { _ in },
        report: @escaping @Sendable (JobState) async -> Void
    ) async -> JobState {
        await report(.preparing)
        guard case .worker(let connection, _) = await selection.choice() else {
            return .failed(.engineMissing(.archive))
        }
        for attempt in 1...Self.attempts {
            let run = { () async throws(JobError) in
                try await self.attempt(members, job, destination, connection, secrets, leftBehind, report)
            }
            do throws(JobError) {
                return .succeeded(try await (attempt < Self.attempts ? run() : connection.isolation.alone(run)))
            } catch {
                switch error {
                case .cancelled: return .cancelled
                case .workerCrashed where attempt < Self.attempts:
                    Self.logger.error("Worker crashed while locking files; retrying once")
                    await report(.retrying)
                case .workerCrashed: break
                default: return .failed(error)
                }
            }
        }
        return .failed(.engineCrashedOnInput)
    }

    /// One pass from staging to publication. Whatever happens, the staging is gone afterwards, or its record is kept for
    /// the orphan reaper.
    private func attempt(
        _ members: [URL], _ job: JobID, _ destination: URL, _ connection: WorkerConnection, _ secrets: JobSecrets,
        _ leftBehind: @Sendable (URL) async -> Void, _ report: @escaping @Sendable (JobState) async -> Void
    ) async throws(JobError) -> PublishedOutput {
        if Task.isCancelled { throw .cancelled }
        let free = freeSpace.freeBytes(at: destination)
        let isCopied = !freeSpace.makesClones(at: destination)
        try DiskPreflight.check(
            estimatedBytes: Self.knownSize(of: members) ?? 0, freeBytes: free, isCopied: isCopied)
        let workspace = try publisher.claimStaging(for: job, in: destination, as: .zip)
        do throws(JobError) {
            try records?.write(
                JobRecord(
                    job: job, ownerPID: getpid(), stagedFile: workspace.stagedFile,
                    volume: VolumeIdentity.of(destination)))
            let output = try await create(
                ArchiveCreateJob(id: job, members: members), workspace, connection, secrets,
                limit: DiskPreflight.outputLimit(freeBytes: free, isCopied: isCopied), report)
            guard output.url == workspace.stagedFile, output.itemCount == nil, !output.isTree else {
                throw .verificationFailed(StagedFile.replacedMessage)
            }
            if Task.isCancelled { throw .cancelled }
            await report(.publishing)
            // The worker may still have the file it wrote, so the app publishes a copy.
            let published = try publisher.publish(
                output, as: namer.lockedArchive(members: members.map(Self.nameAndKind)), in: destination,
                quarantine: Self.quarantine(of: members), writerIsGone: false)
            if await discard(workspace, leftBehind) { records?.remove(job) }
            return published
        } catch {
            if await discard(workspace, leftBehind) { records?.remove(job) }
            throw error
        }
    }

    /// Progress travels through an ordered stream and is drained before this returns, so none follows a later state.
    private func create(
        _ job: ArchiveCreateJob, _ workspace: JobWorkspace, _ connection: WorkerConnection, _ secrets: JobSecrets,
        limit: Int64?, _ report: @escaping @Sendable (JobState) async -> Void
    ) async throws(JobError) -> StagedOutput {
        let (updates, feed) = AsyncStream.makeStream(of: JobProgress.self)
        let forwarder = Task { for await update in updates { await report(.running(update)) } }
        let sink = ProgressSink { feed.yield($0) }
        sink.report(0)
        let context = ExecutionContext(progress: sink, outputByteLimit: limit)
        let result = await Result { () async throws(JobError) in
            try await connection.createArchive(job, in: workspace, context: context, secrets: secrets)
        }
        feed.finish()
        await forwarder.value
        return try result.get()
    }

    /// True when the staging is gone.
    private func discard(_ workspace: JobWorkspace, _ leftBehind: @Sendable (URL) async -> Void) async -> Bool {
        do {
            try publisher.discard(workspace)
            return true
        } catch {
            Self.logger.error("Staging of a lock not removed: \(error.logDescription, privacy: .public)")
            for folder in StagingDirectory.left(of: workspace.stagedFile) { await leftBehind(folder) }
            return false
        }
    }

    private static func nameAndKind(_ url: URL) -> (name: String, isFolder: Bool) {
        (url.lastPathComponent, kind(url)?.st_mode.isFolder ?? false)
    }

    /// The files' size together; nil when a folder is among them, whose size takes a walk to know.
    static func knownSize(of members: [URL]) -> Int64? {
        members.reduce(Int64?(0)) { sum, member in
            guard let sum, let info = kind(member), !info.st_mode.isFolder else { return nil }
            return sum + Int64(info.st_size)
        }
    }

    private static func kind(_ url: URL) -> stat? {
        var info = stat()
        return lstat(url.path, &info) == 0 ? info : nil
    }

    /// The first quarantine on an item or on a file in it (propagated, never lost).
    private static func quarantine(of members: [URL]) -> Data? {
        for member in members {
            if let value = Publisher.quarantine(of: member) { return value }
            guard kind(member)?.st_mode.isFolder == true,
                let inside = FileManager.default.enumerator(at: member, includingPropertiesForKeys: nil)
            else { continue }
            for case let file as URL in inside where kind(file)?.st_mode.isRegular == true {
                if let value = Publisher.quarantine(of: file) { return value }
            }
        }
        return nil
    }
}

extension mode_t {
    fileprivate var isFolder: Bool { self & S_IFMT == S_IFDIR }
    fileprivate var isRegular: Bool { self & S_IFMT == S_IFREG }
}
