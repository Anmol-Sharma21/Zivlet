import AppKit
import ZivletActions
import ZivletCore
import ZivletRuntime
import ZivletUI

/// EXTRACT in the app: archives that open without a password run at once in one batch; each locked ZIP asks for
/// its password at the wheel's place and runs on its own, as a conversion of it does. Cards, Undo and Retry are those of
/// any batch.
@MainActor
final class ExtractWiring {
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

    /// A failed card's Retry comes here too, with the archives that failed.
    func run(_ urls: [URL], from origin: BatchOrigin) {
        let flow = flow(from: origin)
        Task { if let notice = await flow.run(urls, near: origin.point).notice { present(notice, origin.point) } }
    }

    /// The flow with this prompter, or another one (the DEBUG demo answers for itself).
    func flow(from origin: BatchOrigin, prompter: (any PasswordPrompting)? = nil) -> LockedConversionFlow {
        let conversions = self.conversions
        let expectBatch = self.expectBatch
        return LockedConversionFlow(
            inspect: { files in await conversions.inspectLocks(files) }, prompter: prompter ?? self.prompter,
            submitPlain: { files in
                expectBatch(origin)
                await conversions.extract(files)
            },
            attempt: { file, secrets in
                expectBatch(origin)
                return await conversions.extract([file], secrets: [file: secrets])[file] ?? .cancelled
            })
    }
}
