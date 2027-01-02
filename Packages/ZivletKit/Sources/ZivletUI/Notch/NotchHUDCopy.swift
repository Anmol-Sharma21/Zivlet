import Foundation
import ZivletActions
import ZivletCore
import ZivletRuntime

/// The Notch HUD's own words; everything else comes from `HUDCopy`, `ResultCardModel`,
/// `BatchPresentation` and `ActionResult`.
enum NotchHUDCopy {
    static let islandLabel = "Zivlet progress and results"
    static let showAction = "Show Progress and Results"

    static func jobs(_ count: Int) -> String { "\(count) jobs" }
    /// A failed list row's short status (*new*).
    static let failedStatus = "Failed"

    /// "holiday.mov → MP4"; the target alone before the first file starts.
    static func workingTitle(_ snapshot: BatchSnapshot, registry: FormatRegistry = .standard) -> String {
        let name = snapshot.current?.item.name ?? snapshot.items.first?.name
        if let tool = snapshot.tool {
            return tool.isMerge ? "\(tool.workingTitle) PDFs" : "\(tool.workingTitle) \(name ?? "PDFs")"
        }
        if let mode = snapshot.protect { return name.map { "\(mode.workingTitle) \($0)" } ?? mode.workingTitle }
        if snapshot.isExtraction {
            let title = BatchPresentation.workingTitle(snapshot)
            return name.map { "\(title) \($0)" } ?? title
        }
        let target = registry.format(snapshot.target).wheelLabel
        guard let name else { return target }
        return "\(name) → \(target)"
    }

    /// The whole percent the working card and the list show; nil while the length is unknown.
    static func percent(_ snapshot: BatchSnapshot) -> String? {
        snapshot.isIndeterminate ? nil : "\(Int((snapshot.fraction * 100).rounded(.down)))%"
    }
    static let leftBehind = "A hidden folder couldn't be removed."
    static func more(_ count: Int) -> String { "+\(count) more" }
    static func failedCount(_ count: Int) -> String { "\(count) failed" }

    /// "Saved photo.jpg · 2.1 MB → 640 KB": an example, in front of the card's size line.
    static func saved(_ snapshot: BatchSnapshot) -> String { LinePart.joined(savedParts(snapshot)) }

    /// "Saved photo.jpg" gives way; " · 2.1 MB → 640 KB" stays whole.
    static func savedParts(_ snapshot: BatchSnapshot) -> [LinePart] {
        if snapshot.protect != nil || snapshot.isExtraction, !snapshot.outputs.isEmpty {
            let shown = BatchPresentation.make(snapshot)
            return [
                LinePart(text: shown.title, givesWay: false), LinePart(text: " · \(shown.subtitle)", givesWay: true),
            ]
        }
        if !snapshot.alreadyOptimal.isEmpty, snapshot.outputs.isEmpty {
            return [
                LinePart(text: "Already optimal", givesWay: false),
                LinePart(text: " · \(BatchPresentation.make(snapshot).subtitle)", givesWay: true),
            ]
        }
        guard let saved = SavedOutputs(snapshot.outputs), let sizes = ResultCardModel.sizes(snapshot)
        else { return [LinePart(text: BatchPresentation.make(snapshot).title, givesWay: false)] }
        return [
            LinePart(text: "Saved \(saved.label)", givesWay: true), LinePart(text: " · \(sizes)", givesWay: false),
        ]
    }

    /// "Saved photo.jpg" (gives way) and "2.1 MB → 640 KB" (stays) in two styles.
    static func savedLine(_ snapshot: BatchSnapshot) -> NotchToastLine {
        split(savedParts(snapshot), secondaryGivesWay: false)
    }

    /// The reason without its full stop (stays) and the file name (gives way) in two styles.
    static func failureLine(_ snapshot: BatchSnapshot) -> NotchToastLine {
        split(failureParts(snapshot), secondaryGivesWay: true)
    }

    /// The first part as the primary line, the rest without its separator as the secondary one.
    private static func split(_ parts: [LinePart], secondaryGivesWay: Bool) -> NotchToastLine {
        guard let first = parts.first, parts.count > 1 else { return NotchToastLine(primary: parts) }
        let rest = LinePart.joined(Array(parts.dropFirst()))
        let secondary = rest.hasPrefix(" · ") ? String(rest.dropFirst(3)) : rest
        return NotchToastLine(primary: [first], secondary: secondary, secondaryGivesWay: secondaryGivesWay)
    }

    /// The card's title and subtitle on one line.
    static func failure(_ snapshot: BatchSnapshot) -> String { LinePart.joined(failureParts(snapshot)) }

    /// The reason stays (without its full stop before the separator); the name after it gives way.
    static func failureParts(_ snapshot: BatchSnapshot) -> [LinePart] {
        if snapshot.failures.isEmpty, let folder = snapshot.items.lazy.compactMap(\.leftBehind).first {
            return [
                LinePart(text: String(leftBehind.dropLast()), givesWay: false),
                LinePart(text: " · \(folder.lastPathComponent)", givesWay: true),
            ]
        }
        let shown = BatchPresentation.make(snapshot)
        guard !shown.subtitle.isEmpty else { return [LinePart(text: shown.title, givesWay: false)] }
        let reason = shown.title.hasSuffix(".") ? String(shown.title.dropLast()) : shown.title
        return [LinePart(text: reason, givesWay: false), LinePart(text: " · \(shown.subtitle)", givesWay: true)]
    }

    /// A finished batch, announced once: "Saved photo.jpg" (medium), or the failure card's title (high).
    static func announcement(finished snapshot: BatchSnapshot) -> Announcement {
        let shown = BatchPresentation.make(snapshot)
        guard snapshot.failures.isEmpty else { return Announcement(text: shown.title, highPriority: true) }
        guard !snapshot.hasLeftovers else { return Announcement(text: leftBehind, highPriority: true) }
        let text = SavedOutputs(snapshot.outputs).map { "Saved \($0.label)" } ?? shown.title
        return Announcement(text: text, highPriority: false)
    }

    static func action(_ result: ActionResult) -> String { result.toast ?? result.card?.title ?? "" }

    /// "Converting to PNG, file0.heic": announced once when a batch appears.
    static func started(_ snapshot: BatchSnapshot) -> String {
        let title = HUDCopy.title(snapshot)
        guard let name = snapshot.current?.item.name ?? snapshot.items.first?.name else { return title }
        return "\(title), \(name)"
    }

    /// The form a screen reader speaks: separators as words, so it does not read "right arrow".
    static func spoken(_ line: String) -> String {
        line.replacingOccurrences(of: " · ", with: ", ").replacingOccurrences(of: " → ", with: " to ")
    }
}
