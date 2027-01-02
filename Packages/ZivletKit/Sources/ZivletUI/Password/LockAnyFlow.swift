import CoreGraphics
import Foundation
import ZivletActions
import ZivletCore
import ZivletRuntime

/// LOCK on the Actions wheel from drop to jobs: any files and folders, one sheet, then one locked ZIP of them all,
/// one each, or PDFs locked as they are. The app gives it the real service and prompter; tests give fakes.
@MainActor
public struct LockAnyFlow {
    private let prompter: any PasswordPrompting
    private let submitter: any ProtectSubmitting & LockAnySubmitting

    public init(prompter: any PasswordPrompting, submitter: any ProtectSubmitting & LockAnySubmitting) {
        self.prompter = prompter
        self.submitter = submitter
    }

    /// What to say when nothing was started; nil after a Cancel or when the jobs' own card tells the rest.
    public func run(_ urls: [URL], near point: CGPoint?) async -> ActionResult? {
        let request: ActionRequest
        do {
            request = try ActionRequest(action: .lock, urls: urls, optionHeld: false)
        } catch {
            return .failed(ActionCard(title: error.userMessage, lines: Self.lines(ActionRequest.screen(urls).rejected)))
        }
        // An archive that lacks an item of the drop would be worse than none.
        guard request.rejected.isEmpty else {
            let title = ActionError.nothingLocal(.lock).userMessage
            return .failed(ActionCard(title: title, lines: Self.lines(request.rejected)))
        }
        guard request.items.count <= ArchiveCreateJob.memberCounts.upperBound else {
            return .failed(ActionCard(title: Self.tooMany))
        }
        let offer = LockAnyPlanner.offer(for: request.items, isFolder: Self.isFolder)
        return await ask(request.items, offer, near: point) { LockAnyPlanner.archives(request.items, $0) }
    }

    /// A failed card's Retry: the archives that were not made, grouped as they were.
    public func retry(_ retry: ProtectRetry, near point: CGPoint?) async -> ActionResult? {
        await ask(retry.archives.flatMap { $0 }, LockAnyOffer(), near: point) { _ in retry.archives }
    }

    private func ask(
        _ items: [URL], _ offer: LockAnyOffer, near point: CGPoint?, archives: (LockAnyChoice) -> [[URL]]
    ) async -> ActionResult? {
        let request = PasswordRequest(
            mode: .lock, files: ProtectBatch.names(items), near: point, families: [], lockAny: offer)
        switch await prompter.ask(request) {
        case .cancelled: return nil
        case .unavailable: return .failed(ActionCard(title: ToolWindowCoordinator.windowBusy))
        case .secrets(let secrets, _, let restrictions, _, let choice):
            let choice = offer.allowed(choice ?? offer.initial)
            if choice.keepsFormat {
                let each = Dictionary(items.map { ($0, secrets) }) { first, _ in first }
                _ = await submitter.protect(items, spec: ProtectSpec(mode: .lock(restrictions)), secrets: each)
            } else {
                await submitter.lockAny(archives(choice), secrets: secrets)
            }
            return nil
        }
    }

    private static let tooMany =
        "Zivlet locks up to \(ArchiveCreateJob.memberCounts.upperBound) items at a time. Put them in a folder and lock that."

    private static func lines(_ rejected: [RejectedItem]) -> [String] { rejected.map(\.cardLine) }

    private static func isFolder(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
    }
}
