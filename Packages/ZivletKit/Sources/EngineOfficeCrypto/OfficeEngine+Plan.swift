import Foundation
import ZivletCore
import ZivletEngineKit

/// Which files each mode takes, decided without a password.
extension OfficeEngine {
    static func plan(_ request: JobRequest, workspace: JobWorkspace) throws(JobError) -> ExecutionPlan {
        guard case .protect(let spec) = request.operation else {
            throw .pairNotSupported(request.input.format, request.target)
        }
        let mode = try mode(of: spec)
        let input = try protection(OfficeProbe.classify(request.input.url))
        try check(mode, takes: input)
        do {
            return try ExecutionPlan(
                engine: .office, stages: [.office(OfficeStage(source: request.input.url, mode: mode, input: input))],
                stageWeights: [1], lanes: [.cpu], outputFormat: request.input.format,
                stagedFile: workspace.stagedFile)
        } catch {
            throw .internalInvariant(planMessage)
        }
    }

    private static func mode(of spec: ProtectSpec) throws(JobError) -> OfficeStage.Mode {
        switch spec.mode {
        case .lock(nil): .lock
        // The sheet offers restrictions for PDFs alone; locking without them would drop what was asked for.
        case .lock: throw .internalInvariant(planMessage)
        case .unlock: .unlock
        case .changePassword: .change
        }
    }

    static func check(_ mode: OfficeStage.Mode, takes input: OfficeProtection) throws(JobError) {
        switch (mode, input) {
        case (.lock, .plain), (.unlock, .agile), (.unlock, .standard), (.change, .agile), (.change, .standard): return
        case (.lock, _): throw .alreadyEncrypted
        case (.unlock, .plain), (.change, .plain): throw .unsupportedInput(.notLocked)
        }
    }

    static func protection(_ result: OfficeProbe.Result) throws(JobError) -> OfficeProtection {
        switch result {
        case .plain: .plain
        case .agile: .agile
        case .standard: .standard
        case .irm: throw .drmProtected
        case .unsupported: throw .unsupportedEncryption
        case .notEncryptedPackage: throw .unsupportedInput(.contentMismatch)
        case .damaged: throw .unsupportedInput(.officeDamaged)
        case .tooLarge: throw .unsupportedInput(.officeTooLarge)
        case .unreadable: throw .unsupportedInput(.unreadable)
        }
    }
}

/// LOCK · UNLOCK's look at a dropped file, in the worker.
public struct OfficeProbeReader: OfficeInspecting {
    public init() {}

    public func inspect(_ url: URL) async -> Result<OfficeProtection, JobError> {
        do {
            return .success(
                try await BlockingWork.run { _ throws(JobError) in
                    try OfficeEngine.protection(OfficeProbe.classify(url))
                })
        } catch {
            return .failure(error)
        }
    }
}
