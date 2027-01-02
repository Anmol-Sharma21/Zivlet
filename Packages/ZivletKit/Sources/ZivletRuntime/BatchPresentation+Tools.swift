import Foundation
import ZivletCore

/// What a batch saved, in the words the card and the island share: a folder counts as the files in it.
public struct SavedOutputs: Sendable, Equatable {
    /// "Sunset.png", "Report Pages", "3 files" or "2 folders".
    public let label: String
    /// "16 files" when folders are all there is; the label says nothing about what is in them.
    public let contents: String?
    public let byteCount: Int64
    public let hasFolders: Bool

    /// Nil when nothing was saved.
    public init?(_ outputs: [PublishedOutput]) {
        guard let first = outputs.first else { return nil }
        let folders = outputs.count { $0.itemCount != nil }
        let files = outputs.map { $0.itemCount ?? 1 }.reduce(0, +)
        let isAllFolders = folders == outputs.count
        byteCount = outputs.map(\.byteCount).reduce(0, +)
        hasFolders = folders > 0
        contents = isAllFolders ? Self.files(files) : nil
        label =
            if outputs.count == 1 {
                first.url.lastPathComponent
            } else {
                isAllFolders ? "\(folders) folders" : Self.files(files)
            }
    }

    private static func files(_ count: Int) -> String { count == 1 ? "1 file" : "\(count) files" }
}

/// The PDF tools' words.
extension PDFToolSpec {
    public var workingTitle: String {
        switch self {
        case .merge: "Merging"
        case .split: "Splitting"
        case .compress: "Compressing"
        }
    }

    /// "None of the 3 files could be …".
    var participle: String {
        switch self {
        case .merge: "merged"
        case .split: "split"
        case .compress: "compressed"
        }
    }
}

extension BatchSnapshot {
    /// Files Compress could not make smaller: they stay as they are, which is no failure.
    public var alreadyOptimal: [String] { items.filter { $0.state == .failed(.alreadyOptimal) }.map(\.name) }
}

extension BatchPresentation {
    /// More files than this are counted in one note.
    static let namedOptimalFiles = 3

    /// The notes for files left as they were beside others that were saved or failed.
    static func optimalNotes(_ names: [String]) -> [String] {
        guard names.count > namedOptimalFiles else {
            return names.map { "\($0): \(JobErrorCopy.copy(for: .alreadyOptimal).message)" }
        }
        return ["\(names.count) files already optimal: left as they are."]
    }

    /// Every file was left as it was.
    static func unchanged(_ names: [String]) -> BatchPresentation {
        let isOne = names.count == 1
        return BatchPresentation(
            phase: .unchanged,
            title: isOne ? JobErrorCopy.copy(for: .alreadyOptimal).message : "Already optimal: left as they are.",
            subtitle: isOne ? names[0] : "\(names.count) files", fraction: nil, notes: [], detail: nil)
    }
}
