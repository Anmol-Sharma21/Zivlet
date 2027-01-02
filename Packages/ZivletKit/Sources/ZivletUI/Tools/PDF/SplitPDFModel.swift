import Foundation
import ZivletCore
import ZivletRuntime
import ZivletSettings

/// SPLIT's remembered choices. Typed ranges belong to one file and are not remembered.
nonisolated public struct SplitOptions: RememberedToolOptions {
    public enum Kind: String, Codable, Sendable, CaseIterable { case everyPage, everyN, ranges, oddEven }

    static let smallestN = 2
    public static let defaults = SplitOptions(kind: .everyPage, n: smallestN)

    public let kind: Kind
    /// How many pages each file gets.
    public let n: Int

    public init(kind: Kind, n: Int) {
        self.kind = kind
        self.n = max(n, Self.smallestN)
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            kind: try values.decodeIfPresent(Kind.self, forKey: .kind) ?? .everyPage,
            n: try values.decodeIfPresent(Int.self, forKey: .n) ?? Self.smallestN)
    }
}

/// The Split PDF window: how the pages are shared out, and how many files that makes. Each file is its own
/// job, so Apply is on as long as one of them can be split this way.
struct SplitPDFModel: @MainActor PDFToolModel {
    /// The stepper's end for a file whose pages are unknown.
    static let unknownReach = 1_000

    private(set) var files: [PDFToolFile]
    private(set) var kind: SplitOptions.Kind
    private(set) var ranges = ""
    private let remembered: SplitOptions
    private var chosenN: Int?

    init(files: [URL], remembered: SplitOptions) {
        self.files = [PDFToolFile](files)
        self.remembered = remembered
        kind = remembered.kind
    }

    /// From two pages a file to all but one.
    var stepRange: ClosedRange<Int> {
        let known = files.allSatisfy { $0.pages != nil || $0.refusal != nil }
        let last = known ? (files.compactMap(\.pages).max() ?? 0) - 1 : Self.unknownReach
        return SplitOptions.smallestN...max(last, SplitOptions.smallestN)
    }

    var n: Int { Self.clamp(chosenN ?? remembered.n, stepRange) }

    func with(facts: [PDFFileFacts]) -> Self { changed { $0.files = files.with(facts: facts) } }
    func choosing(_ kind: SplitOptions.Kind) -> Self { changed { $0.kind = kind } }
    func typing(_ ranges: String) -> Self { changed { $0.ranges = ranges } }
    func stepping(to n: Int) -> Self { changed { $0.chosenN = Self.clamp(n, stepRange) } }

    private func changed(_ change: (inout Self) -> Void) -> Self {
        var copy = self
        change(&copy)
        return copy
    }

    private static func clamp(_ n: Int, _ range: ClosedRange<Int>) -> Int {
        min(max(n, range.lowerBound), range.upperBound)
    }

    var mode: SplitMode {
        switch kind {
        case .everyPage: .everyPage
        case .everyN: .every(n)
        case .ranges: .ranges(ranges)
        case .oddEven: .oddEven
        }
    }

    var options: SplitOptions { SplitOptions(kind: kind, n: chosenN ?? remembered.n) }

    /// "16 files", or what is known of it; nil when nothing can be split this way or the files are not read yet.
    var caption: String? {
        guard files.isRead else { return nil }
        let ends = files.map(end)
        let made = ends.compactMap { if case .files(let count) = $0 { count } else { nil } }.reduce(0, +)
        let locked = ends.count { $0 == .unknown }
        let left = ends.count - locked - ends.count { if case .files = $0 { true } else { false } }
        guard made > 0 || locked > 0 else { return nil }
        let count = made == 1 ? "1 file" : "\(made) files"
        let first =
            switch (made, locked) {
            case (0, 1): "Zivlet asks for the password next."
            case (0, _): "Zivlet asks for the passwords next."
            case (_, 0): count
            case (_, 1): "\(count) · more from the locked PDF"
            default: "\(count) · more from the locked PDFs"
            }
        let rest = left == 0 ? nil : "\(left) PDF\(left == 1 ? "" : "s") can't be split this way"
        return [first, rest].compactMap { $0 }.joined(separator: " · ")
    }

    var window: ToolWindowModel {
        window(
            .pdfSplit, title: files.count == 1 ? "Split PDF" : "Split PDFs", apply: "Split", reason: problem)
    }

    var request: PDFToolRequest? { request(.split(mode)) }

    /// Why no file can be split this way.
    private var problem: String? {
        let problems = files.map(end).compactMap { if case .problem(let text) = $0 { text } else { nil } }
        return problems.count == files.count ? problems.first : nil
    }

    private enum End: Equatable { case files(Int), unknown, problem(String) }

    private func end(_ file: PDFToolFile) -> End {
        if let refusal = file.refusal { return .problem(JobErrorCopy.copy(for: refusal).message) }
        do throws(PageRangeError) {
            guard let pages = file.pages else {
                // Without its pages only the writing of the ranges can be checked.
                if kind == .ranges { _ = try PageRanges.parse(ranges, pageCount: .max) }
                return .unknown
            }
            return .files(try SplitParts.make(mode, pageCount: pages).count)
        } catch {
            return .problem(error.message)
        }
    }
}
