import Darwin
import Foundation
import ZivletCore
import ZivletEngineKit
import os

/// What the scheduler observes of a job.
public enum JobEvent: Sendable, Equatable {
    case submitted(BatchID, [JobRequest])
    case changed(BatchID, JobID, JobState)
    /// Plan notes for the result card ("Transparency flattened onto white").
    case noted(BatchID, JobID, [PlanNote])
    /// A folder with the job's working files could not be removed; it may be told after the batch's end.
    case leftBehind(BatchID, JobID, URL)
    /// Every job of the batch reached a terminal state.
    case finished(BatchID)
}

/// The services one job uses; shared by all jobs of a scheduler.
struct JobServices: Sendable {
    let engines: [any Engine]
    let publisher: Publisher
    let gates: LaneGates
    let records: JobRecordStore?
    let processes: any ProcessInspecting
    let freeSpace: any FreeSpaceReading
    let clock: @Sendable () -> Duration
}

/// One job, Request → Probe → Plan → Admit → Execute → Verify → Publish, each step producing one immutable
/// value. Every failure ends in a terminal state with the staging file and the job record removed.
struct JobPipeline: Sendable {
    static let logger = Logger(subsystem: "app.zivlet.Zivlet", category: "scheduler")

    let services: JobServices
    let request: JobRequest
    /// The job's passwords, lent to each step; the batch wipes them when the job ends.
    let secrets: JobSecrets?
    let report: @Sendable (JobState) async -> Void
    /// Moves the job to `.publishing` unless it was cancelled first; false means "do not publish".
    let beginPublishing: @Sendable () async -> Bool
    let noted: @Sendable ([PlanNote]) async -> Void
    let leftBehind: @Sendable (URL) async -> Void

    /// `@concurrent`: the job runs on the global executor, never on the scheduler actor. A worker crash
    /// gets one more attempt from the start, behind the retry gate so retries run one at a time, and with the worker
    /// to itself, so a second crash is its own file's and names it. Other failures end the job at
    /// once. A job for the worker's engines holds the worker's shared permit for its whole first attempt.
    @concurrent func run() async -> JobState {
        await report(.preparing)
        let isolation = (try? selectEngine()).flatMap { ($0 as? any WorkerHosted)?.workerIsolation }
        let first = await firstAttempt(isolation)
        guard first == .failure(.workerCrashed) else { return Self.state(first) }
        JobPipeline.logger.error("Worker crashed during job \(request.id, privacy: .public); retrying once")
        let second = await retryAttempt(isolation)
        if second == .failure(.workerCrashed) { return .failed(.engineCrashedOnInput) }
        return Self.state(second)
    }

    private func firstAttempt(_ isolation: WorkerIsolation?) async -> Result<PublishedOutput, JobError> {
        guard let isolation else { return await attempt() }
        do {
            return try await isolation.shared { () async throws(JobError) in await attempt() }
        } catch {
            return .failure(error)
        }
    }

    private func retryAttempt(_ isolation: WorkerIsolation?) async -> Result<PublishedOutput, JobError> {
        do {
            return try await services.gates.retry.withPermit { () async throws(JobError) in
                if Task.isCancelled { throw .cancelled }
                await report(.retrying)
                guard let isolation else { return await attempt() }
                return try await isolation.alone { () async throws(JobError) in await attempt() }
            }
        } catch {
            return .failure(error)
        }
    }

    private static func state(_ result: Result<PublishedOutput, JobError>) -> JobState {
        switch result {
        case .success(let published): .succeeded(published)
        case .failure(.cancelled): .cancelled
        case .failure(let error): .failed(error)
        }
    }

    /// One pass from staging to publication. Whatever happens, the staging is gone afterwards (or its record is kept
    /// for the orphan reaper).
    private func attempt() async -> Result<PublishedOutput, JobError> {
        var workspace: JobWorkspace?
        do {
            let engine = try selectEngine()
            try await checkAvailability(engine)
            try checkFreeSpace(engine)
            let claimed = try services.publisher.claimStaging(for: request)
            workspace = claimed
            let record = JobRecord(
                job: request.id, ownerPID: getpid(), stagedFile: claimed.stagedFile,
                volume: VolumeIdentity.of(request.destination))
            try services.records?.write(record)
            let published = try await convert(engine, workspace: claimed, record: record)
            if await cleanUp(claimed) { services.records?.remove(request.id) }
            return .success(published)
        } catch {
            if let workspace, await !cleanUp(workspace) { return .failure(error) }
            services.records?.remove(request.id)
            return .failure(error)
        }
    }

    /// What admission learned before the engine ran: the content overrode the extension.
    private var admissionNotes: [PlanNote] {
        request.input.namedFormat == nil ? [] : [.sniffed(request.input.format)]
    }

    /// The job is over, one way or the other. A staging folder that cannot be removed is logged and its job record
    /// kept, so the orphan reaper retries at the next launch, and the user is told where it is. True when the staging
    /// is gone.
    private func cleanUp(_ workspace: JobWorkspace) async -> Bool {
        do {
            try services.publisher.discard(workspace)
            return true
        } catch {
            Self.logger.error(
                "Staging not removed for job \(request.id, privacy: .public): \(error.logDescription, privacy: .public)"
            )
            for folder in StagingDirectory.left(of: workspace.stagedFile) { await leftBehind(folder) }
            return false
        }
    }

    private func convert(_ engine: any Engine, workspace: JobWorkspace, record: JobRecord) async throws(JobError)
        -> PublishedOutput
    {
        let plan = try await services.gates.preparation.withPermit { () async throws(JobError) in
            try await engine.prepare(request, workspace: workspace, secrets: secrets)
        }
        let planned = admissionNotes + plan.notes
        if !planned.isEmpty { await noted(planned) }
        let lane = plan.lanes.first ?? .cpu
        let output = try await services.gates.semaphore(for: lane).withPermit { () async throws(JobError) in
            try await JobSignposts.interval("execute") { () async throws(JobError) in
                try await execute(engine, plan: plan, record: record)
            }
        }
        if !output.withdrawnNotes.isEmpty || !output.foundNotes.isEmpty {  // what the run found replaces the plan's
            await noted(planned.filter { !output.withdrawnNotes.contains($0) } + output.foundNotes)
        }
        await report(.verifying)
        try await JobSignposts.interval("verify") { () async throws(JobError) in
            try await engine.verify(output, plan: plan, secrets: secrets)
        }
        let held = try await services.gates.semaphore(for: lane).withPermit { () async throws(JobError) in
            try JobSignposts.interval("hold") { () throws(JobError) in
                try services.publisher.hold(output, for: request, writerIsGone: Self.writerIsGone(after: engine))
            }
        }
        guard await beginPublishing() else { throw .cancelled }
        return try JobSignposts.interval("publish") { () throws(JobError) in
            try services.publisher.publish(held, for: request)
        }
    }

    /// Of a worker's output the app takes a copy, since the worker may still have the file. A helper's process has
    /// ended.
    static func writerIsGone(after engine: any Engine) -> Bool { !(engine is any WorkerHosted) }

    /// Progress travels through an ordered stream and is drained before `execute` returns, so the scheduler never
    /// sees a progress update after the job moved on to verification.
    private func execute(_ engine: any Engine, plan: ExecutionPlan, record: JobRecord) async throws(JobError)
        -> StagedOutput
    {
        let (updates, feed) = AsyncStream.makeStream(of: JobProgress.self)
        let report = self.report
        let forwarder = Task { for await update in updates { await report(.running(update)) } }
        let sink = ProgressSink(clock: services.clock) { feed.yield($0) }
        sink.report(0)
        let limit = DiskPreflight.outputLimit(
            freeBytes: services.freeSpace.freeBytes(at: request.destination), isCopied: isCopied(from: engine))
        let context = ExecutionContext(progress: sink, spawned: spawnRecorder(record), outputByteLimit: limit)
        let result: Result<StagedOutput, JobError>
        do {
            result = .success(try await engine.execute(plan, context: context, secrets: secrets))
        } catch {
            result = .failure(error)
        }
        feed.finish()
        await forwarder.value
        return try result.get()
    }

    /// Adds the helper's PID and executable path to the job record (orphan reaper input).
    private func spawnRecorder(_ record: JobRecord) -> @Sendable (Int32) -> Void {
        let services = self.services
        return { pid in
            do {
                try services.records?.write(
                    record.with(
                        childPID: pid, childPath: services.processes.executablePath(pid),
                        childStart: services.processes.startTime(pid)))
            } catch {
                Self.logger.error("Job record not updated: \(String(describing: error), privacy: .private)")
            }
        }
    }

    private func selectEngine() throws(JobError) -> any Engine {
        guard let engine = services.engines.first(where: { $0.handles(request.pair) }) else {
            throw .pairNotSupported(request.input.format, request.target)
        }
        return engine
    }

    /// Estimates the output at the source's size, a merge's at the sum of its inputs'; the 512 MB reserve covers growth
    /// such as MP3 → WAV until plans carry their own estimates. Whether the app takes a copy of the output that needs
    /// room of its own.
    private func isCopied(from engine: any Engine) -> Bool {
        !Self.writerIsGone(after: engine) && !services.freeSpace.makesClones(at: request.destination)
    }

    private func checkFreeSpace(_ engine: any Engine) throws(JobError) {
        let estimate = request.inputs.reduce(Int64(0)) { sum, input in
            let (total, overflowed) = sum.addingReportingOverflow(input.byteCount)
            return overflowed ? .max : total
        }
        try DiskPreflight.check(
            estimatedBytes: estimate, freeBytes: services.freeSpace.freeBytes(at: request.destination),
            isCopied: isCopied(from: engine))
    }

    private func checkAvailability(_ engine: any Engine) async throws(JobError) {
        if case .unavailable(let missing) = await engine.availability(of: request.pair) {
            throw .routeUnavailable(request.input.format, request.target, missing)
        }
    }
}
