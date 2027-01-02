import Foundation
import Observation
import SwiftUI
import ZivletCore
import ZivletRuntime
import ZivletSettings

/// The model a PDF tool's view draws and edits.
@Observable
final class PDFToolState<Model: PDFToolModel> {
    private(set) var model: Model
    @ObservationIgnored var changed: (Model) -> Void = { _ in }

    init(_ model: Model) { self.model = model }

    func update(_ change: (Model) -> Model) {
        let next = change(model)
        guard next != model else { return }
        model = next
        changed(next)
    }
}

/// A PDF tool in the tool window. It opens at once and reads the files meanwhile; Apply remembers the
/// choices and hands the request on.
final class PDFToolContent<Model: PDFToolModel>: WindowToolContent {
    let state: PDFToolState<Model>
    let view: AnyView
    var modelChanged: (ToolWindowModel) -> Void = { _ in }
    private let remember: (Model) -> Void
    private let submit: (PDFToolRequest) -> Void
    private var reading: Task<Void, Never>?

    init(
        _ model: Model, facts: @escaping ([URL]) async -> [PDFFileFacts],
        view: (PDFToolState<Model>) -> AnyView, remember: @escaping (Model) -> Void,
        submit: @escaping (PDFToolRequest) -> Void
    ) {
        let state = PDFToolState(model)
        self.state = state
        self.view = view(state)
        self.remember = remember
        self.submit = submit
        state.changed = { [weak self] in self?.modelChanged($0.window) }
        let files = model.files.urls
        reading = Task { [weak state] in
            let read = await facts(files)
            guard !Task.isCancelled else { return }
            state?.update { $0.with(facts: read) }
        }
    }

    var model: ToolWindowModel { state.model.window }

    func apply() -> Bool {
        guard let request = state.model.request else { return false }
        remember(state.model)
        submit(request)
        return true
    }

    func cancel() { reading?.cancel() }

    /// The files were read (tests wait for it).
    func loaded() async { await reading?.value }
}

/// Makes the three windows' contents. `facts` reads the files in the worker; `submit` starts the tool.
public struct PDFToolContents {
    private let store: ToolOptionsStore
    private let facts: ([URL]) async -> [PDFFileFacts]
    private let submit: (PDFToolRequest) -> Void

    public init(
        store: ToolOptionsStore, facts: @escaping ([URL]) async -> [PDFFileFacts],
        submit: @escaping (PDFToolRequest) -> Void
    ) {
        self.store = store
        self.facts = facts
        self.submit = submit
    }

    /// The window of a PDF tool for PDFs; nil for any other tool or file.
    public func content(for tool: ToolID, urls: [URL]) -> (any WindowToolContent)? {
        // Without ⌥ SPLIT never reaches a window.
        switch PDFToolRouting.route(tool: tool, formats: PDFToolRouting.formats(urls), optionHeld: true) {
        case .window(.compress): compress(urls)
        case .window(.split): split(urls)
        case .window(.merge): merge(urls)
        case .splitEveryPage, .notMine: nil
        }
    }

    func compress(_ files: [URL]) -> PDFToolContent<CompressPDFModel> {
        let model = CompressPDFModel(
            files: files, remembered: store.load(CompressOptions.self, for: .shrink),
            decimalSeparator: Locale.current.decimalSeparator ?? ".")
        return PDFToolContent(
            model, facts: facts, view: { AnyView(CompressPDFView(state: $0)) },
            remember: { [store] in store.save($0.options, for: .shrink) }, submit: submit)
    }

    func split(_ files: [URL]) -> PDFToolContent<SplitPDFModel> {
        PDFToolContent(
            SplitPDFModel(files: files, remembered: store.load(SplitOptions.self, for: .pdfSplit)), facts: facts,
            view: { AnyView(SplitPDFView(state: $0)) },
            remember: { [store] in store.save($0.options, for: .pdfSplit) }, submit: submit)
    }

    func merge(_ files: [URL]) -> PDFToolContent<MergePDFModel> {
        PDFToolContent(
            MergePDFModel(files: files), facts: facts, view: { AnyView(MergePDFView(state: $0)) },
            remember: { _ in }, submit: submit)
    }
}
