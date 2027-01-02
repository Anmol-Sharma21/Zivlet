import Foundation
import ZivletCore

/// EXTRACT's words: the card says "Extracted", and counts archives, not the files in them.
extension BatchPresentation {
    static let extractingTitle = "Extracting"
    static let extractedTitle = "Extracted"

    static func extraction(_ snapshot: BatchSnapshot, notes: [String]) -> BatchPresentation {
        let saved = snapshot.outputs
        let total = snapshot.items.count
        guard let failed = snapshot.items.first(where: \.state.isFailure), case .failed(let error) = failed.state else {
            let subtitle = saved.count == 1 ? saved[0].url.lastPathComponent : "\(saved.count) archives"
            return BatchPresentation(
                phase: .succeeded, title: extractedTitle, subtitle: subtitle, fraction: nil, notes: notes, detail: nil)
        }
        let copy = JobErrorCopy.copy(for: error, fileName: failed.name)
        let reason = "\(failed.name): \(copy.message)"
        guard saved.isEmpty else {
            return BatchPresentation(
                phase: .partial, title: "Extracted \(saved.count) of \(total) archives", subtitle: reason,
                fraction: nil, notes: notes, detail: copy.detail)
        }
        return BatchPresentation(
            phase: .failed, title: total == 1 ? copy.message : "None of the \(total) archives could be extracted",
            subtitle: total == 1 ? failed.name : reason, fraction: nil, notes: notes, detail: copy.detail)
    }
}
