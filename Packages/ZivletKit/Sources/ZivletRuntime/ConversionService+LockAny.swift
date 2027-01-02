import Foundation
import ZivletCore

/// Runs LOCK on any files for its flow; `ConversionService` is the real one.
public protocol LockAnySubmitting: Sendable {
    @discardableResult
    func lockAny(_ archives: [[URL]], secrets: JobSecrets) async -> BatchID
}

extension ConversionService: LockAnySubmitting {
    /// LOCK on any files: each group of files and folders becomes one AES-256 ZIP beside its first item, one after
    /// the other, shown as one batch. Returns when it ends; the secrets are wiped then.
    @discardableResult
    public func lockAny(_ archives: [[URL]], secrets: JobSecrets) async -> BatchID {
        let batch = BatchID()
        let jobs = archives.filter { !$0.isEmpty }.map { members in
            LockAnyJob(id: JobID(), members: members, destination: factory.destination(for: members[0]))
        }
        begin(
            BatchSnapshot(batch: batch, target: .zip, protect: .lock(nil), items: jobs.map(\.item)),
            members: Dictionary(uniqueKeysWithValues: jobs.map { ($0.id, $0.members) }))
        let task = Task { await self.run(jobs, in: batch, secrets: secrets) }
        lockTasks[batch] = task
        await task.value
        lockTasks[batch] = nil
        return batch
    }

    private func run(_ jobs: [LockAnyJob], in batch: BatchID, secrets: JobSecrets) async {
        for job in jobs {
            let final = await lock(job, in: batch, secrets: secrets)
            apply(.changed(batch, job.id, final))
        }
        secrets.wipeAll()
        apply(.finished(batch))
    }

    private func lock(_ job: LockAnyJob, in batch: BatchID, secrets: JobSecrets) async -> JobState {
        if Task.isCancelled { return .cancelled }
        guard let locker else { return .failed(.engineMissing(.archive)) }
        return await locker.lock(job.members, as: job.id, in: job.destination, secrets: secrets) { folder in
            await self.tell(.leftBehind(batch, job.id, folder), folder)
        } report: { state in
            await self.apply(.changed(batch, job.id, state))
        }
    }

    private func tell(_ event: JobEvent, _ folder: URL) {
        leftByLocks.append(folder)
        apply(event)
    }

    /// Quit: stops every lock and waits for its cleanup until `deadline`. True when all stopped in time.
    func stopLocks(until deadline: ContinuousClock.Instant) async -> Bool {
        for task in lockTasks.values { task.cancel() }
        while !lockTasks.isEmpty {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: JobScheduler.shutdownPoll)
        }
        return true
    }
}

/// One archive to be made.
private struct LockAnyJob {
    let id: JobID
    let members: [URL]
    let destination: URL

    var item: BatchItem {
        let first = members[0]
        let beside = first.deletingLastPathComponent().standardizedFileURL.path
        let size = LockService.knownSize(of: members)
        return BatchItem(
            job: id, name: members.count == 1 ? first.lastPathComponent : "\(members.count) items", state: .queued,
            weight: Double(size ?? 1),
            source: ItemSource(
                url: first, byteCount: size,
                fallbackFolder: destination.standardizedFileURL.path == beside ? nil : destination))
    }
}
