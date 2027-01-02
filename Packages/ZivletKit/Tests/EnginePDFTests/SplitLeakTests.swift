import CoreGraphics
import EngineTestSupport
import Foundation
import PDFKit
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import EnginePDF

/// A part goes to someone who was not given the other pages, so it must hold nothing of them; and it still has to
/// show its own page as the whole document does.
@Suite("A part holds only its own pages")
struct SplitLeakTests {
    private func parts(of source: URL, in rig: PDFToolRig) async throws -> [URL] {
        Self.parts(of: try await rig.run(.split(.everyPage), source).output)
    }

    private static func parts(of output: StagedOutput) -> [URL] {
        (1...2).map { output.url.appending(path: "X 00\($0).pdf") }
    }

    @Test(arguments: PDFFixtures.SharedResources.allCases)
    func aPartLacksThePicturesOfTheOtherPages(resources: PDFFixtures.SharedResources) async throws {
        let rig = try PDFToolRig()
        let source = try PDFFixtures.sharing(resources, in: rig.dir.url)

        let parts = try await parts(of: source, in: rig)

        for (index, part) in parts.enumerated() {
            let data = try Data(contentsOf: part)
            #expect(holds(data, PDFFixtures.mark(page: index + 1)))
            #expect(!holds(data, PDFFixtures.mark(page: 2 - index)))
        }
    }

    @Test(arguments: PDFFixtures.SharedResources.allCases)
    func aPartShowsItsPageAsTheWholeDoes(resources: PDFFixtures.SharedResources) async throws {
        let rig = try PDFToolRig()
        let source = try PDFFixtures.sharing(resources, in: rig.dir.url)

        let parts = try await parts(of: source, in: rig)

        for (index, part) in parts.enumerated() {
            let before = try pixels(source, page: index)
            #expect(try pixels(part, page: 0) == before)
            #expect(Set(before).count > 1)
            // Viewers that look further find the picture a form names and does not have, and must go on finding it.
            if resources == .formMissingName {
                #expect(holds(try Data(contentsOf: part), "/Im\(index + 1)"))
            }
        }
    }

    /// A form is read once, however often and however deep it is drawn.
    @Test(arguments: PDFFixtures.HardDrawing.allCases)
    func aPageThatIsHardToFollowIsStillTakenApart(way: PDFFixtures.HardDrawing) async throws {
        let rig = try PDFToolRig()
        let source = try PDFFixtures.drawing(way, in: rig.dir.url)

        let output = try await rig.run(.split(.everyPage), source).output
        let parts = Self.parts(of: output)

        for (index, part) in parts.enumerated() {
            let data = try Data(contentsOf: part)
            #expect(holds(data, PDFFixtures.mark(page: index + 1)))
            #expect(!holds(data, PDFFixtures.mark(page: 2 - index)))
            let before = try pixels(source, page: index)
            #expect(try pixels(part, page: 0) == before)
            // A viewer gives up on forms this deep.
            if way != .deep { #expect(Set(before).count > 1) }
        }
        #expect(output.foundNotes.isEmpty)
    }

    /// The part shows what it showed, and whoever gets it is told what else may be in it.
    @Test(arguments: [PDFFixtures.Unreadable.form, .appearance])
    func aPartWithContentNobodyCanReadSaysSo(what: PDFFixtures.Unreadable) async throws {
        let rig = try PDFToolRig()
        let source = try PDFFixtures.unreadable(what, in: rig.dir.url)

        let output = try await rig.run(.split(.everyPage), source).output

        #expect(output.foundNotes == [.partsHoldMore(parts: [1], count: 1)])
        let parts = Self.parts(of: output)
        for (index, part) in parts.enumerated() {
            let before = try pixels(source, page: index)
            #expect(try pixels(part, page: 0) == before)
            #expect(Set(before).count > 1)
        }
        // The control: a mark that is there is found, also the one of the page the part was not given.
        let first = try Data(contentsOf: parts[0])
        #expect(holds(first, PDFFixtures.mark(page: 1)) && holds(first, PDFFixtures.mark(page: 2)))
        #expect(!holds(try Data(contentsOf: parts[1]), PDFFixtures.mark(page: 1)))
    }

    /// qpdf's check reads what a page itself draws, so such a part is never handed out.
    @Test func aPageNobodyCanReadIsNotSplitOff() async throws {
        let rig = try PDFToolRig()
        let source = try PDFFixtures.unreadable(.content, in: rig.dir.url)

        let error = try await rig.refusal(.split(.everyPage), source)

        #expect(error == .verificationFailed("The PDF did not pass qpdf's check."))
    }

    @Test(arguments: PDFFixtures.LeadToOtherPage.allCases)
    func nothingOnAPageBringsAnotherPageAlong(lead: PDFFixtures.LeadToOtherPage) async throws {
        let rig = try PDFToolRig()
        let source = try PDFFixtures.leading(lead, in: rig.dir.url)

        let first = try #require(try await parts(of: source, in: rig).first)

        let data = try Data(contentsOf: first)
        #expect(holds(data, PDFFixtures.mark(page: 1)))
        #expect(!holds(data, PDFFixtures.mark(page: 2)))
        #expect(PDFDocument(url: first)?.page(at: 0)?.annotations.count == 1)
        if lead == .defaultFonts { #expect(holds(data, "/Helvetica") && holds(data, "/Courier")) }
    }

    /// A name says nothing about what it is the name of.
    @Test func aPictureOrAFontMayHaveAnyName() async throws {
        let rig = try PDFToolRig()
        let source = try PDFFixtures.oddNames(in: rig.dir.url)
        for (index, part) in try await parts(of: source, in: rig).enumerated() {
            let before = try pixels(source, page: index)
            #expect(try pixels(part, page: 0) == before)
            #expect(Set(before).count > 2)
        }
    }

    @Test func fontsThatShareAGlyphKeepTheirOwnPictures() async throws {
        let rig = try PDFToolRig()
        let source = try PDFFixtures.sharedGlyph(in: rig.dir.url)
        for (index, part) in try await parts(of: source, in: rig).enumerated() {
            let before = try pixels(source, page: index)
            #expect(try pixels(part, page: 0) == before)
            #expect(Set(before).count > 1)
            let data = try Data(contentsOf: part)
            #expect(holds(data, PDFFixtures.mark(page: index + 1)) && !holds(data, PDFFixtures.mark(page: 2 - index)))
        }
    }

    /// Without the layers' settings a viewer shows them all, and without the default colour space another grey.
    @Test(arguments: PDFFixtures.LayerList.allCases.filter { $0 != .endless })
    func aLayerThatIsSwitchedOffStaysOff(list: PDFFixtures.LayerList) async throws {
        let rig = try PDFToolRig()
        let source = try PDFFixtures.layered(in: rig.dir.url, list: list)
        let parts = try await parts(of: source, in: rig)
        for (index, part) in parts.enumerated() {
            #expect(try pixels(part, page: 0) == pixels(source, page: index))
            let data = try Data(contentsOf: part)
            #expect(holds(data, PDFFixtures.mark(page: index + 1)) && !holds(data, PDFFixtures.mark(page: 2 - index)))
            #expect(holds(data, "/Order") && data.count < 10_000, "\(data.count) bytes")
            // Only page 1's layer is in the list that doubles.
            #expect(try layersListed(in: part) > 0 || list == .doubles && index == 1)
        }
    }

    /// Past the most items a list is followed for, the rest is left out. The layers show as they did; only a viewer's
    /// list of them is short.
    @Test func aListOfLayersNobodyCouldReadIsCutShort() async throws {
        let rig = try PDFToolRig()
        let source = try PDFFixtures.layered(in: rig.dir.url, list: .endless)
        let first = try #require(try await parts(of: source, in: rig).first)
        #expect(try layersListed(in: first) == 100_000)
        #expect(try pixels(first, page: 0) == pixels(source, page: 0))
    }

    /// The layers in a part's list of them, at any depth.
    private func layersListed(in part: URL) throws -> Int {
        let document = try #require(CGPDFDocument(part as CFURL))
        defer { withExtendedLifetime(document) {} }
        let settings = try #require(document.catalog.flatMap { entry("OCProperties", of: $0) })
        var list: CGPDFArrayRef?
        let shown = try #require(entry("D", of: settings))
        guard CGPDFDictionaryGetArray(shown, "Order", &list), let list else { return 0 }
        return layers(in: list)
    }

    private func layers(in list: CGPDFArrayRef) -> Int {
        (0..<CGPDFArrayGetCount(list)).reduce(0) { sum, index in
            var (inner, layer): (CGPDFArrayRef?, CGPDFDictionaryRef?) = (nil, nil)
            if CGPDFArrayGetArray(list, index, &inner), let inner { return sum + layers(in: inner) }
            return sum + (CGPDFArrayGetDictionary(list, index, &layer) ? 1 : 0)
        }
    }

    /// qpdf copies a form's annotations a second time, and the second copies must name each other.
    @Test func aCommentKeepsItsPopupAndAFieldItsValue() async throws {
        let rig = try PDFToolRig()
        let source = try PDFFixtures.commentedForm(in: rig.dir.url)
        let output = try await rig.run(.split(.everyPage), source).output
        let part = output.url.appending(path: "X 001.pdf")
        let document = try #require(CGPDFDocument(part as CFURL))
        defer { withExtendedLifetime(document) {} }
        let page = try #require(document.page(at: 1)?.dictionary)

        #expect(try PDFInspector.inspect(part, password: nil).fieldCount == 1)
        let annotations = try #require(PDFDocument(url: part)?.page(at: 0)?.annotations)
        #expect(annotations.first { $0.type == "Widget" }?.widgetStringValue == "Zivlet")
        let note = try #require(annotation(1, of: page))
        let popup = try #require(annotation(2, of: page))
        let link = try #require(annotation(3, of: page))
        #expect(entry("Popup", of: note) == popup && entry("Parent", of: popup) == note)
        #expect(entry("A", of: link).flatMap { entry("T", of: $0) } == note)
    }
}
