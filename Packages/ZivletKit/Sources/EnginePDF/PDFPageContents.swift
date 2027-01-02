import Foundation
import PDFKit
import ZivletCore

/// What a reader finds on one page of a PDF, for comparing a redrawn file with its input.
struct PDFPageContents: Sendable, Equatable {
    /// Where a link goes.
    enum Target: Sendable, Hashable {
        /// A page of the document, counted from 0.
        case page(Int)
        case address(String)
        /// Something else, or nowhere.
        case other
    }

    /// Reading text means drawing the page, so a longer file's text is read from this many pages.
    static let mostTextPages = 200
    /// Two writers of one page may split or join a few characters; a page that lost more than this has lost text.
    static let textThatMayDiffer = 0.1

    let annotations: Int
    let links: [Target: Int]
    /// The characters that can be selected, without white space; nil when they were not counted.
    let characters: Int?

    /// Page `index` of `document`; nil when PDFKit has no such page.
    init?(_ document: PDFDocument, page index: Int, countingText: Bool) {
        guard let page = document.page(at: index) else { return nil }
        annotations = page.annotations.count
        let targets = page.annotations.filter { $0.type == "Link" }.map { Self.target(of: $0, in: document) }
        links = Dictionary(targets.map { ($0, 1) }, uniquingKeysWith: +)
        characters = countingText ? (page.string ?? "").count { !$0.isWhitespace } : nil
    }

    init(annotations: Int = 0, links: [Target: Int] = [:], characters: Int? = nil) {
        self.annotations = annotations
        self.links = links
        self.characters = characters
    }

    private static func target(of link: PDFAnnotation, in document: PDFDocument) -> Target {
        if let page = (link.destination ?? (link.action as? PDFActionGoTo)?.destination)?.page {
            let index = document.index(for: page)
            return index == NSNotFound ? .other : .page(index)
        }
        return ((link.action as? PDFActionURL)?.url ?? link.url).map { .address($0.absoluteString) } ?? .other
    }

    /// The pages, from 0, whose text is counted: all of them, or that many from the first to the last.
    static func textPages(of count: Int) -> [Int] {
        guard count > mostTextPages else { return Array(0..<count) }
        return (0..<mostTextPages).map { $0 * (count - 1) / (mostTextPages - 1) }
    }

    /// What of `before` this page no longer has; nil when it is all there.
    func lost(from before: PDFPageContents) -> PDFVerifyFailure? {
        if let was = before.characters, let now = characters {
            let fewest = Double(was) * (1 - Self.textThatMayDiffer)
            if Double(now) < fewest { return .text }
        }
        return annotations == before.annotations && links == before.links ? nil : .annotations
    }
}
