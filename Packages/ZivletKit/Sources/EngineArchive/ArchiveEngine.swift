import Darwin
import Foundation
import ZivletCore
import ZivletEngineKit

/// The worker's archive engine: libarchive runs only there, so an untrusted archive never reaches it
/// inside the app. It writes archives from archives and never a file from one. A job's passwords reach each step beside
/// the plan, never inside it.
public struct ArchiveEngine: Engine {
    static let planMessage = "The archive engine got a plan it does not run."
    static let verifyMessage = "The new archive does not read back as it was written."

    /// A wrong password passes ZipCrypto's check for 1 file in 256 and only fails in the data. An unlock starts again
    /// without such a file, at most this often.
    private static let maxLateRefusals = 16

    public let id = EngineID.archive
    let watchdog: ArchiveWatchdog

    public init(watchdog: ArchiveWatchdog = .off) { self.watchdog = watchdog }

    public func handles(_ pair: ConversionPair) -> Bool {
        ConversionPair.archives.contains(pair) || ConversionPair.extractions.contains(pair)
    }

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

    /// Looks at the headers, so that a locked, damaged or foreign file is refused before anything is written.
    public func prepare(_ request: JobRequest, workspace: JobWorkspace, secrets: JobSecrets?) async throws(JobError)
        -> ExecutionPlan
    {
        let input = request.input
        guard handles(request.pair) else { throw .pairNotSupported(input.format, request.target) }
        // Only a ZIP can be locked in a way that its headers tell.
        let facts = try await Self.blocking(watchdog) { flag throws(JobError) -> ArchiveFacts? in
            let volumes = request.inputs.dropFirst().map(\.url)
            let source = try ArchiveSource(input.url, input.format, volumes: volumes, flag: flag)
            return source.format == .zip ? try ArchiveInspector.facts(of: source, flag) : nil
        }
        let stage: ArchiveStage
        switch request.operation {
        case .convert: stage = ArchiveStage(source: input.url, sourceFormat: input.format, work: .convert)
        case .protect(let spec):
            guard let facts else { throw .pairNotSupported(input.format, request.target) }
            stage = ArchiveStage(
                source: input.url, sourceFormat: input.format,
                work: try Self.work(spec, on: facts, secrets: secrets))
        case .extract(let spec): stage = Self.extractStage(request, spec)
        case .pdfTool: throw .pairNotSupported(input.format, request.target)
        }
        let isOpened = !stage.work.setsPasswords && facts?.isLocked == true
        if isOpened, secrets?.input == nil { throw .passwordRequired }
        do {
            return try ExecutionPlan(
                engine: id, stages: [.archive(stage)], stageWeights: [1], lanes: [.cpu], outputFormat: request.target,
                stagedFile: workspace.stagedFile, notes: isOpened && stage.work == .convert ? [.passwordRemoved] : [])
        } catch {
            throw .internalInvariant(Self.planMessage)
        }
    }

    public func execute(_ plan: ExecutionPlan, context: ExecutionContext, secrets: JobSecrets?) async throws(JobError)
        -> StagedOutput
    {
        let stage = try Self.stage(of: plan)
        if case .extract(let published) = stage.work {
            return try await extract(stage, published: published, plan: plan, context: context, secrets: secrets)
        }
        guard let kind = LibArchiveWriter.Kind(plan.outputFormat) else { throw .internalInvariant(Self.planMessage) }
        let passwords = try Self.passwords(for: stage.work, secrets)
        let written = try await Self.blocking(watchdog) { flag throws(JobError) in
            let source = try ArchiveSource(stage.source, stage.sourceFormat, flag: flag)
            return try Self.eachForm(of: passwords.input) { password throws(JobError) in
                let locks = ArchiveRewrite.Locks(password: password, leavesOthersOut: passwords.leavesOthersOut)
                return try Self.withoutLateRefusals(locks) { locks throws(JobError) in
                    let writer = try LibArchiveWriter(
                        plan.stagedFile, kind, lock: passwords.lock, byteLimit: context.outputByteLimit)
                    let rewrite = try ArchiveRewrite(
                        source, locks, writer: writer, kind: kind,
                        flag: flag, progress: context.progress)
                    return (writer, rewrite)
                }
            }
        }
        return StagedOutput(
            format: plan.outputFormat, url: plan.stagedFile, byteCount: written.byteCount,
            skipped: written.skipped.isEmpty ? nil : written.skipped)
    }

    public func verify(_ output: StagedOutput, plan: ExecutionPlan, secrets: JobSecrets?) async throws(JobError) {
        if output.isTree { return try await verifyExtraction(output) }
        let lock = try Self.passwords(for: Self.stage(of: plan).work, secrets).lock
        try await Self.blocking(watchdog) { flag throws(JobError) in
            do throws(JobError) {
                try ArchiveCheck.run(output.url, output.format, lock: lock, flag: flag)
            } catch {
                throw error == .cancelled ? error : .verificationFailed(Self.verifyMessage)
            }
        }
    }
}

extension ArchiveEngine {
    /// libarchive's calls block and keep to one thread, with its locale, watched for memory.
    static func blocking<Value: Sendable>(
        _ watchdog: ArchiveWatchdog, _ work: @escaping @Sendable (CancellationFlag) throws(JobError) -> Value
    ) async throws(JobError) -> Value {
        try await BlockingWork.run { flag throws(JobError) in
            try watchdog.guarding { () throws(JobError) in
                try LibArchiveSession.run { () throws(JobError) in try work(flag) }
            }
        }
    }

    private static func stage(of plan: ExecutionPlan) throws(JobError) -> ArchiveStage {
        guard plan.engine == .archive, plan.stages.count == 1, let stage = plan.stages.first?.archive else {
            throw .internalInvariant(planMessage)
        }
        // A lock that the output's format does not have would be left off without a word.
        guard !stage.work.setsPasswords || (stage.sourceFormat == .zip && plan.outputFormat == .zip) else {
            throw .internalInvariant(planMessage)
        }
        return stage
    }

    /// Runs attempts made by `start` until one gets through, each without the entries that failed too late before.
    private static func withoutLateRefusals(
        _ locks: ArchiveRewrite.Locks,
        _ start: (ArchiveRewrite.Locks) throws(JobError) -> (LibArchiveWriter, ArchiveRewrite)
    ) throws(JobError) -> (byteCount: Int64, skipped: SkippedItems) {
        var locks = locks
        while true {
            let (writer, rewrite) = try start(locks)
            do throws(JobError) {
                let skipped = try rewrite.run()
                return (try writer.finish(), skipped)
            } catch {
                guard let entry = rewrite.refusedEntry, locks.excluded.count < maxLateRefusals else { throw error }
                locks.excluded.insert(entry)
                locks.hasSeemedToOpen = locks.hasSeemedToOpen || rewrite.hasSeemedToOpen
            }
        }
    }

    /// Does `attempt` with each Unicode form of the password until one opens the archive. Each is a whole new attempt:
    /// libarchive tries the passwords it holds entry by entry, and would mix them. One that seemed to open a file may be
    /// the wrong form, so the others are tried too.
    static func eachForm<Value>(
        of typed: JobSecret?, _ attempt: (JobSecret?) throws(JobError) -> Value
    ) throws(JobError) -> Value {
        guard let typed else { return try attempt(nil) }
        var (result, failure): (Value?, JobError) = (nil, .wrongPassword)
        try PasswordForms.eachForm(of: typed) { form throws(JobError) in
            do throws(JobError) {
                result = try attempt(form)
            } catch {
                switch error {
                case .wrongPassword: break
                case .unsupportedInput(.damagedOrOtherPassword): failure = error
                default: throw error
                }
            }
            return result != nil
        }
        guard let result else { throw failure }
        return result
    }
}
