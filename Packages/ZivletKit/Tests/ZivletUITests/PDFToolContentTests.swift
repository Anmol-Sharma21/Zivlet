import AppKit
import SwiftUI
import Testing
import ZivletCore
import ZivletNotch
import ZivletNotchCore
import ZivletRuntime
import ZivletSettings

@testable import ZivletUI

@Suite("The PDF tools' windows")
@MainActor
struct PDFToolContentTests {
    private typealias Make = PDFToolFixtures

    private func freshStore() throws -> ToolOptionsStore {
        let name = "PDFToolContentTests-\(UUID().uuidString)"
        return ToolOptionsStore(defaults: try #require(UserDefaults(suiteName: name)))
    }

    @Test func optionsComeBackFromTheStore() throws {
        let store = try freshStore()
        store.save(CompressOptions(pdfLevel: .light, fitMB: 2.5), for: .shrink)
        store.save(SplitOptions(kind: .oddEven, n: 7), for: .pdfSplit)
        #expect(store.load(CompressOptions.self, for: .shrink) == CompressOptions(pdfLevel: .light, fitMB: 2.5))
        #expect(store.load(SplitOptions.self, for: .pdfSplit) == SplitOptions(kind: .oddEven, n: 7))
    }

    /// COMPRESS will keep other families' options in the same value, so a missing field is not an error.
    @Test func optionsWithoutTheFieldsOfAPDFGiveTheDefaults() throws {
        #expect(try JSONDecoder().decode(CompressOptions.self, from: Data("{}".utf8)) == .defaults)
        #expect(try JSONDecoder().decode(SplitOptions.self, from: Data("{}".utf8)) == .defaults)
        #expect(
            try JSONDecoder().decode(SplitOptions.self, from: Data(#"{"kind":"everyN","n":-3}"#.utf8)).n >= 2)
    }

    @Test func applySubmitsOnceTheFilesAreReadAndRemembersTheChoice() async throws {
        let store = try freshStore()
        var submitted: [PDFToolRequest] = []
        let content = PDFToolContents(store: store, facts: { _ in [Make.open(8)] }) { submitted.append($0) }
            .split([Make.url("a.pdf")])
        var models: [ToolWindowModel] = []
        content.modelChanged = { models.append($0) }
        #expect(!content.apply(), "nothing is known of the file yet")
        await content.loaded()
        #expect(models.last?.canApply == true)
        content.state.update { $0.choosing(.everyN).stepping(to: 4) }
        #expect(content.apply())
        #expect(submitted == [PDFToolRequest(files: [Make.url("a.pdf")], spec: .split(.every(4)))])
        #expect(store.load(SplitOptions.self, for: .pdfSplit) == SplitOptions(kind: .everyN, n: 4))
    }

    @Test func cancelSubmitsNothingAndRemembersNothing() async throws {
        let store = try freshStore()
        var submitted: [PDFToolRequest] = []
        let content = PDFToolContents(store: store, facts: { _ in [Make.open(8)] }) { submitted.append($0) }
            .compress([Make.url("a.pdf")])
        await content.loaded()
        content.state.update { $0.choosing(.strong) }
        content.cancel()
        #expect(submitted.isEmpty)
        #expect(store.load(CompressOptions.self, for: .shrink) == .defaults)
    }

    @Test func mergeSubmitsTheOrderOnScreen() async throws {
        var submitted: [PDFToolRequest] = []
        let content = PDFToolContents(store: try freshStore(), facts: { _ in [Make.open(1), .locked] }) {
            submitted.append($0)
        }
        .merge([Make.url("a.pdf"), Make.url("b.pdf")])
        await content.loaded()
        content.state.update { $0.movingDown(0) }
        #expect(content.apply())
        #expect(submitted.first?.files == [Make.url("b.pdf"), Make.url("a.pdf")])
    }

    // MARK: What is drawn and read aloud

    @Test func everyControlHasItsOwnWords() {
        #expect(
            CompressPDFView.controlLabels(Make.compress([Make.open(1)]))
                == ["Light", "Balanced", "Strong", "Lossless", "Fit under a size"])
        #expect(
            CompressPDFView.controlLabels(Make.compress([Make.open(1)]).fitting(true))
                == ["Fit under a size", "Size in MB"])
        #expect(
            SplitPDFView.controlLabels(Make.split([Make.open(9)], remembered: SplitOptions(kind: .everyN, n: 4)))
                == ["Every page", "Every 4 pages", "Pages in each file", "Page ranges", "Odd and even pages"])
        #expect(SplitPDFView.controlLabels(Make.split([Make.open(9)]).choosing(.ranges)).contains("Pages to keep"))
        #expect(
            MergePDFView.controlLabels(Make.merge([Make.open(1), .locked]))
                == ["Move File 1.pdf up", "Move File 1.pdf down", "Move File 2.pdf up", "Move File 2.pdf down"])
        #expect(
            MergePDFView.rowLabel(Make.merge([Make.open(1), .locked]), at: 1) == "File 2.pdf, Locked, 2 of 2")
        #expect(
            MergePDFView.rowLabel(Make.merge([.refused(.unsupportedInput(.pdfDamaged)), .locked]), at: 0)
                == "File 1.pdf, Can't be read, 1 of 2")
    }

    private static let long = "A very long name of a quarterly report with appendices, final version 2.pdf"

    private func windows() -> [(name: String, model: ToolWindowModel, view: AnyView)] {
        func compress(_ model: CompressPDFModel) -> (ToolWindowModel, AnyView) {
            (model.window, AnyView(CompressPDFView(state: PDFToolState(model))))
        }
        func split(_ model: SplitPDFModel) -> (ToolWindowModel, AnyView) {
            (model.window, AnyView(SplitPDFView(state: PDFToolState(model))))
        }
        func merge(_ model: MergePDFModel) -> (ToolWindowModel, AnyView) {
            (model.window, AnyView(MergePDFView(state: PDFToolState(model))))
        }
        let many = (1...9).map { Make.open($0 * 111) }
        let named = MergePDFModel(files: [Make.url(Self.long), Make.url("b.pdf")])
            .with(facts: [.locked, Make.open(9_000)])
        let all: [(String, (ToolWindowModel, AnyView))] = [
            ("compress", compress(Make.compress([Make.open(3)]))),
            ("compress-form", compress(Make.compress([Make.open(3, fields: true, signed: true), .locked]))),
            ("compress-fit", compress(Make.compress([Make.open(3)]).fitting(true).typing("x"))),
            ("split", split(Make.split([Make.open(63)], remembered: SplitOptions(kind: .everyN, n: 4)))),
            ("split-ranges", split(Make.split([Make.open(3)]).choosing(.ranges).typing("1-3, 9"))),
            ("merge", merge(named)), ("merge-many", merge(Make.merge(many))),
            ("merge-damaged", merge(Make.merge([.refused(.unsupportedInput(.pdfDamaged)), Make.open(2)]))),
        ]
        return all.map { ($0.0, $0.1.0, $0.1.1) }
    }

    /// The window is as wide as every tool window, and its content asks for no more than the room inside.
    @Test(arguments: [
        IslandFinish.glass(band: 0), .solid(band: 0, outline: false), .solid(band: 0, outline: true),
    ])
    func everyStateFitsTheWindow(_ finish: IslandFinish) throws {
        let room = ToolWindowView.width - 2 * IslandContentLook.Spacing.l
        for window in windows() {
            let state = ToolWindowState()
            state.model = window.model
            state.content = window.view
            state.finish = finish
            let image = try #require(ImageRenderer(content: ToolWindowView(state: state)).nsImage)
            #expect(image.size.width == ToolWindowView.width, "\(window.name)")
            let content = NSHostingView(rootView: window.view.frame(width: room))
            #expect(content.fittingSize.width <= room && content.fittingSize.height > 20, "\(window.name)")
        }
    }

    /// Single-line words must fit, since they would be cut and not wrapped.
    @Test func theLevelsFitTheirSegments() {
        let room = ToolWindowView.width - 2 * IslandContentLook.Spacing.l
        let segment = room / CGFloat(CompressOptions.Level.allCases.count) - 2 * PasswordChoiceLook.inset
        for level in CompressOptions.Level.allCases {
            let width = (level.label as NSString).size(
                withAttributes: [.font: IslandContentLook.TypeStyle.secondaryFont]
            ).width
            #expect(width < segment, "\(level.label)")
        }
    }

    /// The window moves when its background is dragged; a row must take the drag itself.
    @Test func draggingARowDoesNotMoveTheWindow() {
        #expect(!DragRegion.Region().mouseDownCanMoveWindow)
    }

    @Test func aDragLandsOnTheRowItIsOver() {
        let height = MergePDFView.rowHeight
        #expect(MergePDFView.target(from: 0, dragged: height * 0.4, count: 4) == 0)
        #expect(MergePDFView.target(from: 0, dragged: height * 1.6, count: 4) == 2)
        #expect(MergePDFView.target(from: 2, dragged: -height * 9, count: 4) == 0)
        #expect(MergePDFView.target(from: 2, dragged: height * 9, count: 4) == 3)
    }
}
