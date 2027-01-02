import Foundation
import ZivletCore

extension ConversionService {
    /// EXTRACT: each archive or RAR set is a job of its own, in one batch.
    @discardableResult
    public func extract(_ files: [URL]) async -> BatchID {
        let (plan, snapshot) = extraction(of: files)
        await start(plan, as: snapshot)
        return snapshot.batch
    }

    /// The same for locked archives, with their passwords; the batch's end is each file's final state.
    public func extract(_ files: [URL], secrets: [URL: JobSecrets]) async -> [URL: JobState] {
        let (plan, snapshot) = extraction(of: files)
        return await runToEnd(plan, as: snapshot, secrets: secrets)
    }

    /// Which files are one job: the parts of a RAR set, or one file. The first of each is the job's source.
    public static func archives(among files: [URL]) -> [[URL]] { JobRequestFactory.archives(among: files) }

    private func extraction(of files: [URL]) -> (RequestPlan, BatchSnapshot) {
        let plan = factory.extractRequests(for: files)
        let snapshot = BatchSnapshot(
            batch: BatchID(), target: plan.requests.first?.target ?? .zip, plan: plan, isExtraction: true)
        // A set comes back whole when it is tried again.
        hold(
            members: Dictionary(uniqueKeysWithValues: plan.requests.map { ($0.id, $0.inputs.map(\.url)) }), of: snapshot
        )
        return (plan, snapshot)
    }
}
