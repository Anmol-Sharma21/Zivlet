import Darwin
import Foundation
import Synchronization
import ZivletCore
import ZivletEngineKit
import ZivletIPC

/// Decides which files each request gives the worker. Plans and outputs come from the worker, which a hostile
/// file may have taken over, so they never widen anything: `prepare` is the app's own request and is remembered under
/// its staging folder, and every later step of that job may name only the inputs and the folder it had. A new archive is
/// one request, the app's own, and nothing of it is remembered.
final class WorkerAccessLedger: Sendable {
    /// From this many jobs on, those whose staging folder is gone are forgotten.
    static let crowd = 512
    static let foreignFiles = JobError.internalInvariant("The worker named files that are not this job's.")

    private struct Job {
        let inputs: Set<String>
        let keepsInput: Bool
        /// Made once, before the worker ever had the folder (`StagingGrant`).
        var grant: StagingGrant?
    }

    private struct State {
        var jobs: [String: Job] = [:]
        var tidyAt = WorkerAccessLedger.crowd
    }

    private let state = Mutex(State())

    /// What `request` needs. A new kind of request must say so here.
    func access(for request: WorkerRequest) throws(JobError) -> RequestAccess {
        switch request {
        case .ping, .capabilities, .cancel, .textCapabilities, .warmUpText: return .none
        case .prepare(let job, let workspace, _):
            let inputs = job.inputs.map(\.url)
            let keepsInput = job.keepsInput
            remember(Job(inputs: Set(inputs.map(\.path)), keepsInput: keepsInput), for: workspace.stagedFile)
            return RequestAccess(reads: inputs, stagedFile: workspace.stagedFile, keepsInput: keepsInput)
        case .execute(_, let plan, _, _): return try access(of: plan)
        case .verify(let output, let plan, _):
            try Self.check(output, isIn: plan.stagedFile)
            return try access(of: plan)
        case .recognizeText(let job, _): return RequestAccess(reads: job.inputs)
        case .readCodes(let job, _): return RequestAccess(reads: job.inputs)
        case .inspectPDFs(let files), .inspectOffice(let files), .inspectArchives(let files):
            return RequestAccess(reads: files)
        case .createArchive(let job, let workspace, _, _):
            return RequestAccess(reads: job.members, stagedFile: workspace.stagedFile)
        #if DEBUG
            case .selfKillForTesting, .setIdleForTesting: return .none
            case .probeConfinementForTesting(let probe):
                return RequestAccess(reads: probe.input.map { [$0] } ?? [], stagedFile: probe.stagedFile)
        #endif
        }
    }

    /// The worker's answer names nothing but the job's own files: the app publishes what it says. A new kind of answer
    /// must say here whether it names any.
    func check(_ reply: WorkerReply, to request: WorkerRequest) throws(JobError) {
        switch reply {
        case .planned(let plan):
            guard case .prepare(_, let workspace, _) = request, plan.stagedFile.path == workspace.stagedFile.path else {
                throw Self.foreignFiles
            }
            _ = try access(of: plan)
        case .staged(let output):
            switch request {
            case .execute(_, let plan, _, _): try Self.check(output, isIn: plan.stagedFile)
            case .createArchive(_, let workspace, _, _): try Self.check(output, isIn: workspace.stagedFile)
            default: throw Self.foreignFiles
            }
        case .pong, .capabilities, .verified, .failed, .accepted, .text, .textFailed, .textCapabilities, .codes,
            .codesFailed, .inspected, .inspectedOffice, .inspectedArchives:
            return
        #if DEBUG
            case .probed: return
        #endif
        }
    }

    private func access(of plan: ExecutionPlan) throws(JobError) -> RequestAccess {
        let sources = plan.workerSources
        guard let job = job(staging: plan.stagedFile),
            sources.allSatisfy({ job.inputs.contains($0.path) })
        else { throw Self.foreignFiles }
        return RequestAccess(reads: sources, stagedFile: plan.stagedFile, keepsInput: job.keepsInput)
    }

    /// The grant made for the job when it was prepared.
    func grant(for stagedFile: URL) -> StagingGrant? { job(staging: stagedFile)?.grant }

    func keep(_ grant: StagingGrant, for stagedFile: URL) {
        state.withLock { $0.jobs[Self.folder(of: stagedFile)]?.grant = grant }
    }

    private func job(staging stagedFile: URL) -> Job? {
        state.withLock { $0.jobs[Self.folder(of: stagedFile)] }
    }

    /// A batch prepares far more jobs than it runs at once, so a job is forgotten only when its folder is gone.
    private func remember(_ job: Job, for stagedFile: URL) {
        state.withLock { state in
            if state.jobs.count >= state.tidyAt {
                state.jobs = state.jobs.filter { Self.isThere($0.key) }
                state.tidyAt = max(Self.crowd, 2 * state.jobs.count)
            }
            state.jobs[Self.folder(of: stagedFile)] = job
        }
    }

    private static func isThere(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 || errno != ENOENT
    }

    /// The staged file, or the staged folder, in the job's own staging folder.
    private static func check(_ output: StagedOutput, isIn stagedFile: URL) throws(JobError) {
        guard folder(of: output.url) == folder(of: stagedFile),
            output.url.deletingPathExtension().lastPathComponent == JobWorkspace.stagedFileStem
        else { throw foreignFiles }
    }

    private static func folder(of stagedFile: URL) -> String { stagedFile.deletingLastPathComponent().path }
}
