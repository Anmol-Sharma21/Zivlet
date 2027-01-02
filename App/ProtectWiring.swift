import AppKit
import ZivletActions
import ZivletCore
import ZivletRuntime
import ZivletUI

/// LOCK · UNLOCK in the app: a drop asks the worker whether each file is locked (no password), opens the
/// right sheet at the wheel's place, and runs one job per file through the conversion service, so its card shows
/// near the drop or at the notch like any batch. A failed card's Retry reopens the sheet for its failed files. When no
/// sheet can open (another tool's window is open), the HUD says so instead of nothing happening.
@MainActor
final class ProtectWiring {
    private let conversions: ConversionService
    private let prompter: any PasswordPrompting
    private let expectBatch: @MainActor @Sendable (BatchOrigin) -> Void
    private let present: @MainActor (ActionResult, CGPoint?) -> Void

    /// `expectBatch` tells the result presenters where a batch is coming from, once per batch; `present` shows
    /// a refusal near the drop or on the island.
    init(
        conversions: ConversionService, prompter: any PasswordPrompting,
        present: @escaping @MainActor (ActionResult, CGPoint?) -> Void,
        expectBatch: @escaping @MainActor @Sendable (BatchOrigin) -> Void
    ) {
        self.conversions = conversions
        self.prompter = prompter
        self.present = present
        self.expectBatch = expectBatch
    }

    func run(_ urls: [URL], near point: CGPoint?) {
        let flow = flow(from: BatchOrigin(point: point))
        Task { refuseIfNeeded(await flow.run(urls, near: point), near: point) }
    }

    func retry(_ retry: ProtectRetry, from origin: BatchOrigin) {
        let flow = flow(from: origin)
        Task { refuseIfNeeded(await flow.retry(retry, near: origin.point), near: origin.point) }
    }

    private func refuseIfNeeded(_ outcome: ProtectBatchOutcome, near point: CGPoint?) {
        if let refusal = outcome.refusal { present(refusal, point) }
    }

    /// The flow with this prompter, or another one (the DEBUG demo answers for itself).
    func flow(from origin: BatchOrigin, prompter: (any PasswordPrompting)? = nil) -> ProtectFlow {
        let conversions = self.conversions
        let expectBatch = self.expectBatch
        let submitter = AnnouncedSubmitter(conversions: conversions) { await expectBatch(origin) }
        return ProtectFlow(
            inspect: { files in await conversions.inspectLocks(files) }, prompter: prompter ?? self.prompter,
            submitter: submitter)
    }
}

/// Each batch is announced to the presenters before it is submitted, so its card opens where the drop was.
private struct AnnouncedSubmitter: ProtectSubmitting {
    let conversions: ConversionService
    let announce: @Sendable () async -> Void

    func protect(_ files: [URL], spec: ProtectSpec, secrets: [URL: JobSecrets]) async -> [URL: JobState] {
        await announce()
        return await conversions.protect(files, spec: spec, secrets: secrets)
    }
}
