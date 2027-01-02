import CoreGraphics
import EngineTestSupport
import Foundation
import PDFKit
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import EnginePDF

/// What a later file's pages point at by name or by object is theirs in the merge too.
@Suite("A merge keeps what the later files' links lead to")
struct MergeLinksTests {
    private func merge(_ files: URL..., in rig: PDFToolRig) async throws -> URL {
        try await rig.run(.merge(others: try files.dropFirst().map(PDFToolRig.item)), files[0]).output.url
    }

    /// The page each link of a page leads to, counted from 0; nil for one that leads nowhere.
    private func targets(of url: URL, page: Int) throws -> [Int?] {
        let document = try #require(CGPDFDocument(url as CFURL))
        defer { withExtendedLifetime(document) {} }
        let dictionary = try #require(document.page(at: page + 1)?.dictionary)
        return PDFFixtures.NamedLink.allCases.map { link in
            guard let link = annotation(link.rawValue, of: dictionary) else { return nil }
            let action = entry("A", of: link)
            let target = array("Dest", of: link) ?? action.flatMap { array("D", of: $0) ?? next($0) }
            return target.flatMap { pageNumber($0, in: document) }
        }
    }

    private func array(_ key: String, of dictionary: CGPDFDictionaryRef) -> CGPDFArrayRef? {
        var found: CGPDFArrayRef?
        return CGPDFDictionaryGetArray(dictionary, key, &found) ? found : nil
    }

    private func next(_ action: CGPDFDictionaryRef) -> CGPDFArrayRef? {
        var following: CGPDFDictionaryRef?
        guard let list = array("Next", of: action), CGPDFArrayGetDictionary(list, 0, &following) else { return nil }
        return following.flatMap { array("D", of: $0) }
    }

    private func pageNumber(_ destination: CGPDFArrayRef, in document: CGPDFDocument) -> Int? {
        var page: CGPDFDictionaryRef?
        guard CGPDFArrayGetDictionary(destination, 0, &page) else { return nil }
        return (0..<document.numberOfPages).first { document.page(at: $0 + 1)?.dictionary == page }
    }

    @Test func aLaterFilesNamesLeadToItsOwnPages() async throws {
        let rig = try PDFToolRig()
        let (first, later) = (try PDFFixtures.named(in: rig.dir.url), try PDFFixtures.linked(in: rig.dir.url))

        let merged = try await merge(first, later, later, in: rig)

        let expected = { (page: Int) in PDFFixtures.NamedLink.allCases.map { $0.leads ? page : nil } }
        #expect(try targets(of: merged, page: 2) == expected(3))
        #expect(try targets(of: merged, page: 4) == expected(5))
    }

    /// PDFKit looks the name up as a viewer does.
    @Test func noLinkOfALaterFileFindsANameOfTheFirst() async throws {
        let rig = try PDFToolRig()
        let (first, later) = (try PDFFixtures.named(in: rig.dir.url), try PDFFixtures.linked(in: rig.dir.url))

        let document = try #require(PDFDocument(url: try await merge(first, later, in: rig)))

        let links = try #require(document.page(at: 2)).annotations
        #expect(links.count == PDFFixtures.NamedLink.allCases.count)
        for link in links {
            let target = link.destination ?? (link.action as? PDFActionGoTo)?.destination
            #expect(target?.page.map(document.index(for:)) != 0)
        }
        // The first file's own link and bookmark still go by its names.
        let own = try #require(document.page(at: 0)?.annotations.first?.destination?.page)
        #expect(document.index(for: own) == 0)
        let bookmark = try #require(document.outlineRoot?.child(at: 0)?.destination?.page)
        #expect(document.index(for: bookmark) == 0)
    }

    /// qpdf copies a form's annotations a second time, and the second copies must name each other.
    @Test func aLaterFilesCommentKeepsItsPopup() async throws {
        let rig = try PDFToolRig()
        let first = try PDFFixtures.plain(in: rig.dir.url, name: "plain.pdf", pages: 1)
        let later = try PDFFixtures.commentedForm(in: rig.dir.url)

        let merged = try await merge(first, later, in: rig)

        let document = try #require(CGPDFDocument(merged as CFURL))
        defer { withExtendedLifetime(document) {} }
        let page = try #require(document.page(at: 2)?.dictionary)
        let note = try #require(annotation(1, of: page))
        let popup = try #require(annotation(2, of: page))
        let button = try #require(annotation(3, of: page))
        #expect(entry("Popup", of: note) == popup && entry("Parent", of: popup) == note)
        #expect(entry("A", of: button).flatMap { entry("T", of: $0) } == note)
        #expect(entry("P", of: note) == page && entry("P", of: popup) == page)
    }

    /// Two files may give the same number to objects that differ.
    @Test func labelsMadeOfObjectsAreCopied() async throws {
        let rig = try PDFToolRig()
        let files = try ["A-", "B-", "C-"].map {
            try PDFFixtures.labelledApart($0, in: rig.dir.url, name: "\($0).pdf")
        }

        let document = try #require(PDFDocument(url: try await merge(files[0], files[1], files[2], in: rig)))

        let labels = (0..<6).map { document.page(at: $0)?.label }
        #expect(labels == ["A-3", "A-4", "B-3", "B-4", "C-3", "C-4"])
    }

    @Test func aFileWithoutLabelsGoesOnCountingBesideOneWith() async throws {
        let rig = try PDFToolRig()
        let plain = try PDFFixtures.plain(in: rig.dir.url, name: "plain.pdf", pages: 2)
        let labelled = try PDFFixtures.labelled(in: rig.dir.url)

        let document = try #require(PDFDocument(url: try await merge(plain, labelled, plain, in: rig)))

        #expect((0..<6).map { document.page(at: $0)?.label } == ["1", "2", "A-1", "A-2", "5", "6"])
    }
}
