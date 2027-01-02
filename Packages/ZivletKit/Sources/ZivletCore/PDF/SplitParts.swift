/// How Split PDF cuts a file.
public enum SplitMode: Sendable, Hashable, Codable {
    case everyPage
    /// A new file every this many pages.
    case every(Int)
    /// One file per range, in typed order (`PageRanges`).
    case ranges(String)
    /// The odd pages in one file, the even ones in another.
    case oddEven
}

/// One output file of a split: its pages in order, counted from 1, and what its name says.
public struct SplitPart: Sendable, Equatable, Codable {
    public enum Label: Sendable, Equatable, Codable {
        /// The part's place among the parts, from 1.
        case numbered(Int)
        case odd, even
    }

    public let pages: [Int]
    public let label: Label

    public init(pages: [Int], label: Label) {
        self.pages = pages
        self.label = label
    }
}

public enum SplitParts {
    public static let maxParts = 10_000
    /// Pages in all parts together: every range is a copy of its pages, and the largest PDF fits twice.
    public static let maxTotalPages = 20_000

    /// The parts `mode` makes of a PDF with `pageCount` pages; at least one, and never more than `maxParts`.
    public static func make(_ mode: SplitMode, pageCount: Int) throws(PageRangeError) -> [SplitPart] {
        guard pageCount > 1 else { throw .singlePage }
        let lists = try pages(mode, pageCount: pageCount)
        guard lists.count <= maxParts else { throw .tooManyItems }
        if mode == .oddEven { return zip(lists, [.odd, .even]).map { SplitPart(pages: $0, label: $1) } }
        return lists.enumerated().map { SplitPart(pages: $1, label: .numbered($0 + 1)) }
    }

    private static func pages(_ mode: SplitMode, pageCount: Int) throws(PageRangeError) -> [[Int]] {
        switch mode {
        case .everyPage: return (1...pageCount).map { [$0] }
        case .every(let step):
            guard step > 0 else { throw .notAPage(String(step)) }
            guard step < pageCount else { throw .everyTooLarge(step) }
            return stride(from: 1, through: pageCount, by: step).map { Array($0...min($0 + step - 1, pageCount)) }
        case .ranges(let text):
            let runs = try PageRanges.parse(text, pageCount: pageCount)
            guard runs.map(\.count).reduce(0, +) <= maxTotalPages else { throw .tooManyPages }
            return runs.map(\.pages)
        case .oddEven: return [1, 2].map { Array(stride(from: $0, through: pageCount, by: 2)) }
        }
    }
}
