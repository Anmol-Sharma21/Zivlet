import Testing
import ZivletCore

@Suite("Page ranges typed in Split PDF")
struct PageRangesTests {
    private static func failure(_ text: String, pages: Int = 63) -> PageRangeError? {
        do {
            _ = try PageRanges.parse(text, pageCount: pages)
            return nil
        } catch {
            return error
        }
    }

    @Test(arguments: [
        ("1-3, 7, 10-end", [PageRun(1, 3), PageRun(7, 7), PageRun(10, 63)]),
        ("z", [PageRun(63, 63)]),
        ("end", [PageRun(63, 63)]),
        ("end-1", [PageRun(63, 1)]),
        ("z-60", [PageRun(63, 60)]),
        ("12-3", [PageRun(12, 3)]),
        (" 1 - 3 ,7 ", [PageRun(1, 3), PageRun(7, 7)]),
        ("2,2,1", [PageRun(2, 2), PageRun(2, 2), PageRun(1, 1)]),
        ("007", [PageRun(7, 7)]),
    ])
    func rangesAreReadInTypedOrder(text: String, runs: [PageRun]) throws {
        #expect(try PageRanges.parse(text, pageCount: 63) == runs)
    }

    @Test(arguments: [
        ("0", PageRangeError.pageZero), ("0-5", .pageZero), ("5-0", .pageZero), ("000", .pageZero),
        ("70", .pastEnd(page: 70, count: 63)), ("1-70", .pastEnd(page: 70, count: 63)),
        ("a", .notAPage("a")), ("1-", .notAPage("1-")), ("-3", .notAPage("-3")), ("1--3", .notAPage("1--3")),
        ("1,,3", .notAPage("")), ("1,", .notAPage("")), ("1 2", .notAPage("1 2")), ("+3", .notAPage("+3")),
        ("１", .notAPage("１")), ("", .empty), ("  ", .empty),
    ])
    func whatIsNotARangeIsNamed(text: String, error: PageRangeError) {
        #expect(Self.failure(text) == error)
    }

    @Test func aThousandItemsAreTheMost() throws {
        let items = { (count: Int) in Array(repeating: "1", count: count).joined(separator: ",") }
        #expect(try PageRanges.parse(items(1_000), pageCount: 63).count == 1_000)
        #expect(Self.failure(items(1_001)) == .tooManyItems)
    }

    @Test func aHugeNumberIsPastTheEnd() {
        let huge = String(repeating: "9", count: 40)
        #expect(Self.failure(huge) == .pastEnd(page: .max, count: 63))
        #expect(Self.failure("1-\(huge)") == .pastEnd(page: .max, count: 63))
    }

    @Test func aRunListsItsPagesForwardsOrBackwards() {
        #expect(PageRun(3, 5).pages == [3, 4, 5] && PageRun(5, 3).pages == [5, 4, 3] && PageRun(4, 4).pages == [4])
    }

    @Test(arguments: [
        (PageRangeError.empty, "Type the pages to keep, like 1-3, 7, 10-end."),
        (.notAPage("abc"), "“abc” isn't a page or a range."),
        (.pageZero, "Pages start at 1."),
        (.pastEnd(page: 70, count: 63), "Page 70 is past the end: this PDF has 63 pages."),
        (.tooManyItems, "Use 1,000 ranges or fewer."),
        (.everyTooLarge(63), "Every 63 pages makes one file. Pick a smaller number."),
        (.singlePage, "This PDF has only one page."),
    ])
    func everyErrorHasItsSentence(error: PageRangeError, message: String) {
        #expect(error.message == message)
    }
}
