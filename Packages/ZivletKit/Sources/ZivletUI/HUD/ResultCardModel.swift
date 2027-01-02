import Foundation
import ZivletCore
import ZivletRuntime

/// What a finished batch's card shows and offers. Pure: derived from the snapshot alone.
public struct ResultCardModel: Sendable, Equatable {
    public enum Button: Sendable, Hashable {
        case undo, reveal, open, copy, showDetails, retry, close
    }

    public static let successLinger = Duration.seconds(4)

    /// Saved, partly saved, failed or cancelled: what the card is about, so no view infers it from its buttons.
    public let phase: BatchPresentation.Phase
    public let title: String
    public let subtitle: String
    /// "photo.png · 2.1 MB → 640 KB", "3 files · 5 MB → 1 MB", or "16 files · 1.2 MB" for a folder, which the title
    /// names; nil when nothing was saved.
    public let sizeLine: String?
    /// The line without the name: "2.1 MB → 640 KB", "16 files · 1.2 MB".
    public let sizes: String?
    public let notes: [String]
    public let details: String?
    public let buttons: [Button]
    /// How long the card stays on its own; nil = until closed (anything that failed).
    public let lingers: Duration?
    public let holdsWhileHovered: Bool
    public let outputs: [URL]
    /// The title says what happened ("Locked with AES-256"), so no surface replaces it with "Saved <name>".
    public let titleSaysWhatHappened: Bool

    public init(_ snapshot: BatchSnapshot, registry: FormatRegistry = .standard) {
        let shown = BatchPresentation.make(snapshot, registry: registry)
        phase = shown.phase
        title = shown.title
        subtitle = shown.subtitle
        sizeLine = Self.sizeLine(snapshot)
        sizes = Self.sizes(snapshot)
        notes = shown.notes
        details = shown.detail
        outputs = snapshot.outputs.map(\.url)
        buttons = Self.buttons(shown, hasDetails: shown.detail != nil)
        lingers = snapshot.failures.isEmpty ? Self.successLinger : nil
        holdsWhileHovered = true
        titleSaysWhatHappened = snapshot.protect != nil || snapshot.isExtraction
    }

    /// Success: Undo, Reveal, Open, Copy. Failure: Show Details (when there are any), Retry, Close. Part of each:
    /// Undo and Reveal for what was saved, then the failure's buttons. A cancel only closes.
    static func buttons(_ shown: BatchPresentation, hasDetails: Bool) -> [Button] {
        let failure: [Button] = (hasDetails ? [.showDetails] : []) + [.retry, .close]
        switch shown.phase {
        case .succeeded: return [.undo, .reveal, .open, .copy]
        case .partial: return [.undo, .reveal] + failure
        case .failed: return failure
        case .working, .cancelled, .unchanged: return [.close]
        }
    }

    static func sizeLine(_ snapshot: BatchSnapshot) -> String? {
        guard let saved = SavedOutputs(snapshot.outputs), let sizes = sizes(snapshot) else { return nil }
        return saved.contents == nil ? "\(saved.label) · \(sizes)" : sizes
    }

    /// Before → after for the saved items only, in Finder's file-size style. After alone where "before" says nothing:
    /// a folder's files are another thing than the one file they came from, and a merge knows its first file's size only.
    static func sizes(_ snapshot: BatchSnapshot) -> String? {
        guard let saved = SavedOutputs(snapshot.outputs) else { return nil }
        let after = size(saved.byteCount)
        if let contents = saved.contents { return "\(contents) · \(after)" }
        if saved.hasFolders || snapshot.tool?.isMerge == true { return after }
        // A dropped folder's size is not known: no number is better than a wrong one.
        let sources = snapshot.items.filter { $0.state.published != nil }.compactMap(\.source)
        guard sources.allSatisfy({ $0.byteCount != nil }) else { return after }
        let before = sources.reduce(Int64(0)) { $0 + ($1.byteCount ?? 0) }
        return "\(size(before)) → \(after)"
    }

    static func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
}

/// The success card's linger: runs from `started`, pauses while hovered, and restarts in full when the
/// pointer leaves. Times are monotonic durations.
public struct LingerTimer: Sendable, Equatable {
    public let duration: Duration
    /// When it runs out; nil while hovered or not started.
    public let deadline: Duration?

    public init(duration: Duration) { self.init(duration: duration, deadline: nil) }

    private init(duration: Duration, deadline: Duration?) {
        self.duration = duration
        self.deadline = deadline
    }

    public func started(at now: Duration) -> LingerTimer { LingerTimer(duration: duration, deadline: now + duration) }
    public func hovered(at now: Duration) -> LingerTimer { LingerTimer(duration: duration, deadline: nil) }
    public func unhovered(at now: Duration) -> LingerTimer { started(at: now) }
    public func expired(at now: Duration) -> Bool { deadline.map { now >= $0 } ?? false }
}
