import Foundation
import ZivletCore
import ZivletRuntime

/// What a PDF tool's Apply starts: the files in order, the first one a merge's own, and the tool.
public struct PDFToolRequest: Sendable, Equatable {
    public let files: [URL]
    public let spec: PDFToolSpec

    public init(files: [URL], spec: PDFToolSpec) {
        self.files = files
        self.spec = spec
    }
}

/// A PDF tool's window as a value: every edit returns a new one.
protocol PDFToolModel: Equatable {
    var files: [PDFToolFile] { get }
    /// The model once the files were read; `facts` are in the order the files were dropped in.
    func with(facts: [PDFFileFacts]) -> Self
    var window: ToolWindowModel { get }
    /// Nil while Apply is off.
    var request: PDFToolRequest? { get }
}

/// A dropped file and, once it was read, what is known of it.
struct PDFToolFile: Sendable, Equatable, Identifiable {
    /// Its place in the drop, which a merge's order does not change.
    let id: Int
    let url: URL
    var facts: PDFFileFacts?

    var name: String { url.lastPathComponent }

    var pages: Int? {
        if case .read(let pages, _, _) = facts { return pages }
        return nil
    }

    var hasFields: Bool {
        if case .read(_, let hasFields, _) = facts { return hasFields }
        return false
    }

    var isSigned: Bool {
        if case .read(_, _, let isSigned) = facts { return isSigned }
        return false
    }

    /// Why the file cannot be worked on.
    var refusal: JobError? {
        if case .refused(let error) = facts { return error }
        return nil
    }
}

extension [PDFToolFile] {
    init(_ urls: [URL]) { self = urls.enumerated().map { PDFToolFile(id: $0.offset, url: $0.element, facts: nil) } }

    func with(facts: [PDFFileFacts]) -> [PDFToolFile] {
        map { PDFToolFile(id: $0.id, url: $0.url, facts: facts.indices.contains($0.id) ? facts[$0.id] : $0.facts) }
    }

    var isRead: Bool { allSatisfy { $0.facts != nil } }
    var urls: [URL] { map(\.url) }

    /// Nothing can run: the first file's reason. One readable file is enough, as each is its own job.
    var refusal: String? {
        let refusals = compactMap(\.refusal)
        guard refusals.count == count, let first = refusals.first else { return nil }
        return JobErrorCopy.copy(for: first).message
    }
}

extension PDFToolModel {
    /// The shell around the tool's content. While the files are being read, Apply is off and the spinner shows.
    func window(_ tool: ToolID, title: String, apply label: String, reason: String?) -> ToolWindowModel {
        let isOff = files.isRead ? reason.flatMap(DisabledReason.init) : nil
        return ToolWindowModel(
            symbol: ToolCatalog.standard.spec(tool).symbolName, title: title,
            fileLine: ToolWindowModel.fileLine(names: files.map(\.name)),
            apply: isOff.map { .disabled(label: label, reason: $0) } ?? .enabled(label: label),
            isBusy: !files.isRead)
    }

    func request(_ spec: PDFToolSpec?) -> PDFToolRequest? {
        guard window.canApply, let spec else { return nil }
        return PDFToolRequest(files: files.urls, spec: spec)
    }
}
