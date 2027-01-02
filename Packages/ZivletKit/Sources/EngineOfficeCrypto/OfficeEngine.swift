import Foundation
import ZivletCore
import ZivletEngineKit

/// The worker's Office engine: locks, unlocks and changes the password of Word, Excel and PowerPoint files.
/// Only the worker hosts it, so an untrusted file is never parsed in the app. It reads the user's file
/// once, into a private copy beside the staged file; every step after that works on the copy. A job's passwords reach
/// each step beside the plan, never inside it.
public struct OfficeEngine: Engine {
    static let planMessage = "The Office engine got a plan it does not run."
    static let stagedFileMessage = "The staged file is not the empty one Zivlet claimed."
    static let passwordMessage = "The password could not be passed to the Office engine."
    static let writeMessage = "The Office file could not be written."
    static let verifyMessage = "The result does not hold the same document."

    public let id = EngineID.office
    private let parameters: AgileEncryptor.Parameters

    public init() { self.init(parameters: .product) }

    /// Weaker encryption, for tests that lock many files.
    init(parameters: AgileEncryptor.Parameters) { self.parameters = parameters }

    public func handles(_ pair: ConversionPair) -> Bool { ConversionPair.protectOffice.contains(pair) }

    public func availability(of pair: ConversionPair) async -> RouteAvailability {
        handles(pair) ? .available : .unavailable([])
    }

    public func prepare(_ request: JobRequest, workspace: JobWorkspace) async throws(JobError) -> ExecutionPlan {
        try await prepare(request, workspace: workspace, secrets: nil)
    }

    public func execute(_ plan: ExecutionPlan, context: ExecutionContext) async throws(JobError) -> StagedOutput {
        try await execute(plan, context: context, secrets: nil)
    }

    public func verify(_ output: StagedOutput, plan: ExecutionPlan) async throws(JobError) {
        try await verify(output, plan: plan, secrets: nil)
    }

    /// Looks at the file without a password, then plans one stage (`OfficeEngine+Plan`).
    public func prepare(_ request: JobRequest, workspace: JobWorkspace, secrets: JobSecrets?) async throws(JobError)
        -> ExecutionPlan
    {
        try await BlockingWork.run { _ throws(JobError) in try Self.plan(request, workspace: workspace) }
    }

    public func execute(_ plan: ExecutionPlan, context: ExecutionContext, secrets: JobSecrets?) async throws(JobError)
        -> StagedOutput
    {
        let run = OfficeRun(
            stage: try Self.stage(of: plan), staged: plan.stagedFile, secrets: secrets, parameters: parameters)
        // The free-disk guard (as the PDF engine's): the output is about the input's size.
        if let limit = context.outputByteLimit, Self.size(of: run.stage.source) >= limit { throw .diskFull }
        let size = try await BlockingWork.run { flag throws(JobError) in
            try run.write(progress: context.progress, isCancelled: { flag.isCancelled })
        }
        return StagedOutput(format: plan.outputFormat, url: plan.stagedFile, byteCount: Int64(size))
    }

    public func verify(_ output: StagedOutput, plan: ExecutionPlan, secrets: JobSecrets?) async throws(JobError) {
        let run = OfficeRun(
            stage: try Self.stage(of: plan), staged: output.url, secrets: secrets, parameters: parameters)
        try await BlockingWork.run { flag throws(JobError) in try run.verify(isCancelled: { flag.isCancelled }) }
    }

    private static func stage(of plan: ExecutionPlan) throws(JobError) -> OfficeStage {
        guard plan.engine == .office, plan.stages.count == 1, let stage = plan.stages.first?.office else {
            throw .internalInvariant(planMessage)
        }
        return stage
    }

    static func size(of url: URL) -> Int64 {
        var info = stat()
        return lstat(url.path, &info) == 0 ? Int64(info.st_size) : 0
    }
}
