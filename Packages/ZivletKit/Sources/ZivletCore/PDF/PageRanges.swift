import Foundation

/// Pages from `first` to `last`, counted from 1; `last` below `first` runs backwards.
public struct PageRun: Sendable, Equatable, Codable {
    public let first: Int
    public let last: Int

    public init(_ first: Int, _ last: Int) {
        self.first = first
        self.last = last
    }

    public var count: Int { abs(last - first) + 1 }
    public var pages: [Int] { first <= last ? Array(first...last) : (last...first).reversed() }
}

/// Why typed ranges, or a way to split, do not fit a PDF; `message` is the sentence the Split window shows.
public enum PageRangeError: Error, Sendable, Equatable {
    case empty
    case notAPage(String)
    case pageZero
    case pastEnd(page: Int, count: Int)
    case tooManyItems
    /// All parts together hold more than `SplitParts.maxTotalPages` pages.
    case tooManyPages
    case everyTooLarge(Int)
    case singlePage

    public var message: String {
        switch self {
        case .empty: "Type the pages to keep, like 1-3, 7, 10-end."
        case .notAPage(let item): "“\(item)” isn't a page or a range."
        case .pageZero: "Pages start at 1."
        case .pastEnd(let page, let count): "Page \(page) is past the end: this PDF has \(count) pages."
        case .tooManyItems: "Use 1,000 ranges or fewer."
        case .tooManyPages: "These ranges add up to more than 20,000 pages."
        case .everyTooLarge(let count): "Every \(count) pages makes one file. Pick a smaller number."
        case .singlePage: "This PDF has only one page."
        }
    }
}

/// The ranges grammar of Split PDF: items separated by commas, each a page or `first-last`; a page is
/// digits, `end` or `z` (both the last page); spaces around them are ignored.
public enum PageRanges {
    public static let maxItems = 1_000

    public static func parse(_ text: String, pageCount: Int) throws(PageRangeError) -> [PageRun] {
        guard !trimmed(text).isEmpty else { throw .empty }
        let items = text.split(separator: ",", maxSplits: maxItems, omittingEmptySubsequences: false)
        guard items.count <= maxItems else { throw .tooManyItems }
        var runs: [PageRun] = []
        for item in items { runs.append(try run(trimmed(item), pageCount: pageCount)) }
        return runs
    }

    private static func run(_ item: String, pageCount: Int) throws(PageRangeError) -> PageRun {
        let ends = item.split(separator: "-", omittingEmptySubsequences: false).map { trimmed($0) }
        guard ends.count <= 2, let first = number(ends.first, pageCount), let last = number(ends.last, pageCount)
        else { throw .notAPage(item) }
        for page in [first, last] {
            guard page > 0 else { throw .pageZero }
            guard page <= pageCount else { throw .pastEnd(page: page, count: pageCount) }
        }
        return PageRun(first, last)
    }

    /// Nil when `text` is no page; a number too large for an Int is the largest one, so it is past any end.
    private static func number(_ text: String?, _ pageCount: Int) -> Int? {
        guard let text, !text.isEmpty else { return nil }
        if text == "end" || text == "z" { return pageCount }
        guard text.utf8.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }) else { return nil }
        return Int(text) ?? .max
    }

    private static func trimmed(_ text: some StringProtocol) -> String { text.trimmingCharacters(in: .whitespaces) }
}
