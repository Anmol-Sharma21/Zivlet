import Foundation
import ZivletCore
import ZivletEngineKit
import ZivletRuntime

/// The Merge PDFs window: the files in the order they are merged in. The first one's bookmarks and details
/// are the new file's.
struct MergePDFModel: @MainActor PDFToolModel {
    struct Row: Equatable, Identifiable {
        let id: Int
        let name: String
        let detail: String
        let isLocked: Bool
    }

    static let maxPages = Int(PDFLimits.maxStructuralPages)

    private(set) var files: [PDFToolFile]

    init(files: [URL]) { self.files = [PDFToolFile](files) }

    private init(ordered: [PDFToolFile]) { files = ordered }

    func with(facts: [PDFFileFacts]) -> Self { Self(ordered: files.with(facts: facts)) }
    func movingUp(_ index: Int) -> Self { index > 0 ? moving(from: index, to: index - 1) : self }
    func movingDown(_ index: Int) -> Self { moving(from: index, to: index + 1) }

    /// The file at `index` put where `target` is, or at the nearest end.
    func moving(from index: Int, to target: Int) -> Self {
        guard files.indices.contains(index) else { return self }
        var ordered = files
        let file = ordered.remove(at: index)
        ordered.insert(file, at: min(max(target, 0), ordered.count))
        return Self(ordered: ordered)
    }

    var rows: [Row] {
        files.map { Row(id: $0.id, name: $0.name, detail: Self.detail($0.facts), isLocked: $0.facts == .locked) }
    }

    var caption: String { "The first file's bookmarks and details are kept." }

    var window: ToolWindowModel { window(.pdfCombine, title: "Merge PDFs", apply: "Merge", reason: problem) }

    var request: PDFToolRequest? { request(.merge(others: [])) }

    private static func detail(_ facts: PDFFileFacts?) -> String {
        switch facts {
        case nil: ""
        case .read(1, _, _): "1 page"
        case .read(let pages, _, _): "\(pages) pages"
        case .locked: "Locked"
        case .refused: "Can't be read"
        }
    }

    /// A merge is one job, so one file that cannot be read stops it.
    private var problem: String? {
        guard PDFToolSpec.mergeInputs.contains(files.count) else {
            return JobErrorCopy.copy(for: .unsupportedInput(.inputCount)).message
        }
        if let file = files.first(where: { $0.refusal != nil }), let refusal = file.refusal {
            return "\(file.name): \(JobErrorCopy.copy(for: refusal).message)"
        }
        guard files.compactMap(\.pages).reduce(0, +) <= Self.maxPages else {
            return "Merge takes up to 10,000 pages."
        }
        return nil
    }
}
