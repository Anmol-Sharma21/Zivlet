import Foundation
import Testing

@testable import ZivletCore

@Suite("Counts of what was left out")
struct SkippedItemsTests {
    @Test func countsAddUpAndZeroIsNothing() {
        let some = SkippedItems([.link: 1, .metadata: 0]).adding(.link).adding(.refusedByDisk, count: 2)
        #expect(some == SkippedItems([.link: 2, .refusedByDisk: 2]) && some.total == 4)
        #expect(SkippedItems([.link: 0]).isEmpty && SkippedItems() == SkippedItems([.special: 0]))
        #expect(some.adding(SkippedItems([.link: 1, .special: 1])).total == 6)
    }

    @Test func theyTravelAsNamedCounts() throws {
        let some = SkippedItems([.link: 2, .companion: 1])
        let data = try JSONEncoder().encode(some)
        #expect(try JSONDecoder().decode(SkippedItems.self, from: data) == some)
        #expect(try JSONDecoder().decode([String: Int].self, from: data) == ["link": 2, "companion": 1])
    }

    /// The worker is not trusted: whatever it counts, the app can add it up.
    @Test func absurdCountsAreBoundedOrRefused() throws {
        let huge = Data("{\"link\":\(Int.max),\"special\":\(Int.max)}".utf8)
        let decoded = try JSONDecoder().decode(SkippedItems.self, from: huge)
        #expect(decoded.adding(decoded).total > 0)
        for bad in [#"{"link":-1}"#, #"{"other":1}"#] {
            #expect(throws: DecodingError.self) {
                try JSONDecoder().decode(SkippedItems.self, from: Data(bad.utf8))
            }
        }
    }
}
