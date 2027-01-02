import Foundation
import ZivletCore
import ZivletEngineKit

/// What the result HUD says for a batch: Zivlet's own wording, derived purely from a
/// snapshot so the view stays a thin renderer.
public struct BatchPresentation: Sendable, Equatable {
    /// `unchanged`: nothing had to be saved, and nothing failed (Compress of files that are optimal already).
    public enum Phase: Sendable, Equatable { case working, succeeded, partial, failed, cancelled, unchanged }

    public let phase: Phase
    public let title: String
    public let subtitle: String
    /// 0…1 while working; nil once finished.
    public let fraction: Double?
    public let notes: [String]
    public let detail: String?

    public var canUndo: Bool { phase == .succeeded || phase == .partial }
    public var canReveal: Bool { canUndo }
    public var canCancel: Bool { phase == .working }

    public static func make(_ snapshot: BatchSnapshot, registry: FormatRegistry = .standard) -> BatchPresentation {
        guard snapshot.isFinished else { return working(snapshot, title: workingTitle(snapshot, registry: registry)) }
        let label = registry.format(snapshot.target).wheelLabel
        let notes =
            snapshot.items.flatMap(\.notes).uniqued().map(noteText) + skippedNotes(snapshot)
            + fallbackNotes(snapshot) + snapshot.items.compactMap(\.leftBehind).map(leftBehindNote)
        if let mode = snapshot.protect {
            let hasOutcome = !snapshot.outputs.isEmpty || !snapshot.failures.isEmpty
            if hasOutcome { return protect(snapshot, mode: mode, notes: notes) }
        }
        if snapshot.isExtraction, !snapshot.outputs.isEmpty || !snapshot.failures.isEmpty {
            return extraction(snapshot, notes: notes)
        }
        let optimal = snapshot.alreadyOptimal
        guard snapshot.failures.isEmpty else {
            return failed(snapshot, notes: notes + optimalNotes(optimal), registry: registry)
        }
        guard let saved = SavedOutputs(snapshot.outputs) else {
            return optimal.isEmpty
                ? cancelled(notes: snapshot.items.compactMap(\.leftBehind).map(leftBehindNote)) : unchanged(optimal)
        }
        let size = ByteCountFormatter.string(fromByteCount: saved.byteCount, countStyle: .file)
        return BatchPresentation(
            phase: .succeeded, title: "Saved \(saved.label)", subtitle: "\(saved.contents ?? label) · \(size)",
            fraction: nil, notes: notes + optimalNotes(optimal), detail: nil)
    }

    private static func cancelled(notes: [String]) -> BatchPresentation {
        BatchPresentation(
            phase: .cancelled, title: "Cancelled", subtitle: "Nothing was saved.", fraction: nil, notes: notes,
            detail: nil)
    }

    /// Says where it is, as the Finder does not show it.
    public static func leftBehindNote(_ folder: URL) -> String {
        "A hidden folder with working files couldn't be removed: "
            + "\((folder.path as NSString).abbreviatingWithTildeInPath). Zivlet tries again when it next opens."
    }

    /// A batch with failures: nothing saved, or a part of it. Files left as they were count on neither side.
    private static func failed(
        _ snapshot: BatchSnapshot, notes: [String], registry: FormatRegistry
    ) -> BatchPresentation {
        let saved = snapshot.outputs
        let total = snapshot.items.count - snapshot.alreadyOptimal.count
        let firstFailure = snapshot.failures.first.map {
            (name: $0.name, copy: JobErrorCopy.copy(for: $0.error, registry: registry, fileName: $0.name))
        }
        let failure = firstFailure.map { "\($0.name): \($0.copy.message)" } ?? ""
        if saved.isEmpty {
            let title =
                total == 1
                ? (firstFailure?.copy.message ?? "")
                : "None of the \(total) files could be \(snapshot.tool?.participle ?? "converted")"
            return BatchPresentation(
                phase: .failed, title: title,
                subtitle: total == 1 ? (firstFailure?.name ?? "") : failure,
                fraction: nil, notes: notes, detail: firstFailure?.copy.detail)
        }
        return BatchPresentation(
            phase: .partial, title: "Saved \(saved.count) of \(total) files", subtitle: failure,
            fraction: nil, notes: notes, detail: firstFailure?.copy.detail)
    }

    static let retryingLine = "The converter stopped unexpectedly. Trying again…"

    private static func working(_ snapshot: BatchSnapshot, title: String) -> BatchPresentation {
        let percent = Int((snapshot.fraction * 100).rounded(.down))
        let position = snapshot.current.map { "\($0.item.name) · \($0.index + 1) of \(snapshot.items.count)" } ?? ""
        let retrying = snapshot.items.contains { $0.state == .retrying }
        let line = snapshot.waitsForRecognition ? TextRecognitionCopy.preparing : "\(position) · \(percent)%"
        return BatchPresentation(
            phase: .working, title: title, subtitle: retrying ? retryingLine : line, fraction: snapshot.fraction,
            notes: [],
            detail: nil)
    }

    public static func noteText(_ note: PlanNote) -> String {
        switch note {
        case .alphaFlattened: "Transparency was flattened onto white."
        case .firstFrameOnly: "Only the first frame or page was kept."
        case .svgRasterizedInPDF: "The drawing was saved as a picture inside the PDF."
        case .hdrToneMapped: "The HDR picture was saved in standard range."
        case .longGIF(let seconds): "Long clips make very large GIFs; this one is \(minutes(seconds))."
        case .sniffed(let format): sniffedText(format)
        case .passwordNotForPreview: "Preview on this Mac can't open it with this password."
        case .passwordRemoved: "The converted file won't have a password."
        case .tagsNotKept: "Tags of the other files were not kept."
        case .lossyOnForms: "Form fields, attachments and screen reader tags may no longer work."
        case .signaturesBroken: "Digital signatures are not valid in the new file."
        case .partsHoldMore(let parts, let count): hiddenContentText(parts, count)
        }
    }

    private static func hiddenContentText(_ parts: [Int], _ count: Int) -> String {
        let who =
            switch (count, parts.count) {
            case (1, 1...): "Part \(parts[0])"
            case (1, _): "One part"
            case (2..., count): "Parts \(parts.map(String.init).formatted(.list(type: .and).locale(english)))"
            case (2..., _): "\(count) parts"
            default: "Some parts"
            }
        return "\(who) may still hold hidden content from other pages."
    }

    private static let english = Locale(identifier: "en")

    /// Labels read with a leading vowel sound take "an": AVIF, AIFF, OGG, OPUS, and the letter names M and S.
    static let anLabels: Set<String> = ["AVIF", "AIFF", "AVI", "OGG", "OPUS", "MP3", "MP4", "M4A", "MKV", "SVG"]

    static func sniffedText(_ format: FormatID) -> String {
        let label = FormatRegistry.standard.format(format).wheelLabel
        return "This file is really \(anLabels.contains(label) ? "an" : "a") \(label); converted as \(label)."
    }

    /// "Saved to Downloads because the original folder is read-only." once per fallback folder that got a result.
    static func fallbackNotes(_ snapshot: BatchSnapshot) -> [String] {
        snapshot.items.filter { $0.state.published != nil }.compactMap(\.source?.fallbackFolder).uniqued().map {
            "Saved to \($0.lastPathComponent) because the original folder is read-only."
        }
    }

    /// What to say about one file's result: how it differs, and what an archive's job left out or couldn't check.
    public static func itemNotes(_ item: BatchItem) -> [String] {
        item.notes.map(noteText) + (item.state.published?.skipped.map(SkippedItemsCopy.notes) ?? [])
    }

    /// What the archives of a batch left out, added up.
    static func skippedNotes(_ snapshot: BatchSnapshot) -> [String] {
        SkippedItemsCopy.notes(snapshot.outputs.compactMap(\.skipped).reduce(SkippedItems()) { $0.adding($1) })
    }

    /// Whole minutes, rounded, at least one: "1 minute", "3 minutes".
    static func minutes(_ seconds: Int) -> String {
        let count = max(Int((Double(seconds) / 60).rounded()), 1)
        return count == 1 ? "1 minute" : "\(count) minutes"
    }

    /// One public log line per finished batch, for example "1 saved, 0 failed, 0 cancelled" (no paths).
    public static func logLine(_ snapshot: BatchSnapshot) -> String {
        let optimal = snapshot.alreadyOptimal.count
        let line =
            "\(snapshot.outputs.count) saved, \(snapshot.failures.count) failed, \(snapshot.cancelledCount) cancelled"
        return optimal == 0 ? line : line + ", \(optimal) already optimal"
    }
}
