import Foundation
import Testing
import ZivletCore

@Suite("The parts a PDF is split into")
struct SplitPartsTests {
    private static func failure(_ mode: SplitMode, pages: Int) -> PageRangeError? {
        do {
            _ = try SplitParts.make(mode, pageCount: pages)
            return nil
        } catch {
            return error
        }
    }

    @Test func everyFourthPageOfSixtyThreeStartsAPart() throws {
        let parts = try SplitParts.make(.every(4), pageCount: 63)
        #expect(parts.count == 16 && parts.first?.pages == [1, 2, 3, 4] && parts.last?.pages == [61, 62, 63])
        #expect(parts.map(\.label) == (1...16).map(SplitPart.Label.numbered))
        #expect(parts.flatMap(\.pages) == Array(1...63))
    }

    @Test func everyPageIsAPart() throws {
        let parts = try SplitParts.make(.everyPage, pageCount: 63)
        #expect(parts.map(\.pages) == (1...63).map { [$0] })
        #expect(try SplitParts.make(.every(1), pageCount: 63) == parts)
    }

    @Test func aRangeIsAPartInTypedOrder() throws {
        let parts = try SplitParts.make(.ranges("3-1, 7, 7"), pageCount: 12)
        #expect(parts.map(\.pages) == [[3, 2, 1], [7], [7]])
        #expect(parts.map(\.label) == [.numbered(1), .numbered(2), .numbered(3)])
    }

    @Test func oddAndEvenPagesAreTwoParts() throws {
        let parts = try SplitParts.make(.oddEven, pageCount: 5)
        #expect(parts == [SplitPart(pages: [1, 3, 5], label: .odd), SplitPart(pages: [2, 4], label: .even)])
    }

    @Test func aStepThatMakesOneFileOrNoneIsRefused() {
        #expect(Self.failure(.every(63), pages: 63) == .everyTooLarge(63))
        #expect(Self.failure(.every(100), pages: 63) == .everyTooLarge(100))
        #expect(Self.failure(.every(62), pages: 63) == nil)
        #expect(Self.failure(.every(0), pages: 63) == .notAPage("0"))
        #expect(Self.failure(.every(-4), pages: 63) == .notAPage("-4"))
        #expect(Self.failure(.every(.max), pages: 63) == .everyTooLarge(.max))
    }

    @Test(arguments: [SplitMode.everyPage, .every(2), .ranges("1"), .oddEven])
    func onePageCannotBeSplit(mode: SplitMode) {
        #expect(Self.failure(mode, pages: 1) == .singlePage)
    }

    @Test func thereAreNeverMorePartsThanTheLimit() throws {
        #expect(try SplitParts.make(.everyPage, pageCount: SplitParts.maxParts).count == SplitParts.maxParts)
        #expect(Self.failure(.everyPage, pages: SplitParts.maxParts + 1) == .tooManyItems)
    }

    /// Every range is a copy of its pages, so a short text could ask for far more than the PDF holds.
    @Test func thePagesOfAllPartsTogetherHaveALimit() throws {
        let whole = { (times: Int) in SplitMode.ranges(Array(repeating: "1-end", count: times).joined(separator: ",")) }
        let message = "These ranges add up to more than 20,000 pages."
        #expect(try SplitParts.make(whole(2), pageCount: 10_000).count == 2)
        #expect(Self.failure(whole(3), pages: 10_000)?.message == message)
        #expect(
            Self.failure(.ranges(Array(repeating: "end-1", count: 1_000).joined(separator: ",")), pages: 10_000)?
                .message == message)
        #expect(Self.failure(.oddEven, pages: 10_000) == nil)
    }

    @Test(arguments: [SplitMode.everyPage, .every(4), .ranges("1-3, z"), .oddEven])
    func aModeSurvivesJSON(mode: SplitMode) throws {
        #expect(try JSONDecoder().decode(SplitMode.self, from: JSONEncoder().encode(mode)) == mode)
    }
}
