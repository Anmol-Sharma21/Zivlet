import CoreGraphics
import Foundation
import ZivletActions
import ZivletCore
import ZivletRuntime

/// Converting a drop that may hold locked files. Everything that opens without a password
/// converts at once in one batch, and so does a file that could not be read, whose job says why. Each locked file is
/// asked for in turn and runs as its own job: a wrong password asks again for that file only, and Cancel skips it.
/// A PDF with restrictions only opens without a password, so its job runs without one, and the owner sheet comes only
/// when the file does not allow what the job does.
@MainActor
public struct LockedConversionFlow {
    /// The files that did not run, for the notice after the sheets; what ran is on its own card. Its Retry comes back
    /// through this flow with `ConversionService.conversionRetry`, so a locked file is asked for again.
    public struct Outcome: Sendable, Equatable {
        public let skipped: [URL]
        /// No sheet could open, because another tool's window is open.
        public let unavailable: Bool

        public var notice: ActionResult? {
            guard !skipped.isEmpty else { return nil }
            let title = unavailable ? ToolWindowCoordinator.windowBusy : "Needs a password"
            return .failed(ActionCard(title: title, lines: skipped.map(\.lastPathComponent)))
        }
    }

    private let inspect: ProtectFlow.Inspect
    private let prompter: any PasswordPrompting
    private let mayNeedOwner: Bool
    private let submitPlain: ([URL]) async -> Void
    private let attempt: (URL, JobSecrets) async -> JobState

    /// `submitPlain` starts a batch without waiting for its end; `attempt` runs one locked file's job to its end.
    /// Without `mayNeedOwner` the job needs no permission, and files with restrictions only go with the open ones.
    public init(
        inspect: @escaping ProtectFlow.Inspect, prompter: any PasswordPrompting, mayNeedOwner: Bool = true,
        submitPlain: @escaping ([URL]) async -> Void, attempt: @escaping (URL, JobSecrets) async -> JobState
    ) {
        self.inspect = inspect
        self.prompter = prompter
        self.mayNeedOwner = mayNeedOwner
        self.submitPlain = submitPlain
        self.attempt = attempt
    }

    public func run(_ files: [URL], near point: CGPoint?) async -> Outcome {
        let inspected = Array(zip(files, await inspect(files)))
        let locked = inspected.filter { Self.isAskedFor($0.1, mayNeedOwner) }.map(\.0)
        let plain = inspected.filter { !Self.isAskedFor($0.1, mayNeedOwner) }.map(\.0)
        let restricted = inspected.filter { $0.1 == .locked(restrictionsOnly: true) }.map(\.0)
        if !plain.isEmpty { await submitPlain(plain) }
        let outcomes: [LockedOutcome<JobState, Never>] = await LockedInputPrompting.unlockEach(
            locked, tryingFirst: Set(restricted), prompter: prompter, near: point
        ) { file, secrets in
            defer { secrets.wipeAll() }
            let state = await attempt(file, secrets)
            switch PDFLockClassifier.need(after: state) {
            case .password: return .stillLocked
            case .owner(let reason, _): return .ownerNeeded(reason: reason)
            case nil: return .opened(state)
            }
        }
        let skipped = zip(locked, outcomes).filter { $0.1 == .skipped || $0.1 == .unavailable }.map(\.0)
        return Outcome(skipped: skipped, unavailable: outcomes.contains(.unavailable))
    }

    private static func isAskedFor(_ found: ProtectInspection, _ mayNeedOwner: Bool) -> Bool {
        found == .locked(restrictionsOnly: false) || mayNeedOwner && found == .locked(restrictionsOnly: true)
    }
}
