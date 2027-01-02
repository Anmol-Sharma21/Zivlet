import AppKit
import ZivletActions
import ZivletCore
import ZivletRuntime
import ZivletUI

/// LOCK on the Actions wheel: a drop of any files or folders asks for one password at the wheel's place, then the
/// conversion service makes the ZIPs (or locks PDFs as they are), so the card, Undo and Retry are those of any batch.
@MainActor
final class LockAnyWiring {
    private let conversions: ConversionService
    private let prompter: any PasswordPrompting
    private let expectBatch: @MainActor @Sendable (BatchOrigin) -> Void
    private let present: @MainActor (ActionResult, CGPoint?) -> Void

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

    func run(_ urls: [URL], from origin: BatchOrigin) {
        let flow = flow(from: origin)
        Task { if let refusal = await flow.run(urls, near: origin.point) { present(refusal, origin.point) } }
    }

    func retry(_ retry: ProtectRetry, from origin: BatchOrigin) {
        let flow = flow(from: origin)
        Task { if let refusal = await flow.retry(retry, near: origin.point) { present(refusal, origin.point) } }
    }

    /// The flow with this prompter, or another one (the DEBUG demo answers for itself).
    func flow(from origin: BatchOrigin, prompter: (any PasswordPrompting)? = nil) -> LockAnyFlow {
        let expectBatch = self.expectBatch
        return LockAnyFlow(
            prompter: prompter ?? self.prompter,
            submitter: AnnouncedLock(conversions: conversions) { await expectBatch(origin) })
    }
}

/// Each batch is announced to the presenters before it is submitted, so its card opens where the drop was.
private struct AnnouncedLock: ProtectSubmitting, LockAnySubmitting {
    let conversions: ConversionService
    let announce: @Sendable () async -> Void

    func protect(_ files: [URL], spec: ProtectSpec, secrets: [URL: JobSecrets]) async -> [URL: JobState] {
        await announce()
        return await conversions.protect(files, spec: spec, secrets: secrets)
    }

    func lockAny(_ archives: [[URL]], secrets: JobSecrets) async -> BatchID {
        await announce()
        return await conversions.lockAny(archives, secrets: secrets)
    }
}
