import Foundation
import Testing

@testable import EnginePDF

@Suite("The smallest candidate is kept, and only when it is smaller than the input")
struct CompressCandidatesTests {
    private func candidate(_ name: String, _ bytes: Int64) -> CompressCandidates.Candidate {
        CompressCandidates.Candidate(url: URL(filePath: "/tmp/\(name)"), byteCount: bytes)
    }

    @Test func theSmallestOneIsPicked() {
        let (a, b, c) = (candidate("a", 90), candidate("b", 70), candidate("c", 80))
        #expect(CompressCandidates.pick([a, b, c], under: 100) == b)
    }

    @Test func theFirstOfTwoEqualOnesIsPicked() {
        let (a, b) = (candidate("a", 70), candidate("b", 70))
        #expect(CompressCandidates.pick([a, b], under: 100) == a)
    }

    @Test(arguments: [70, 69, 0] as [Int64])
    func nothingIsPickedThatIsNotSmallerThanTheInput(input: Int64) {
        #expect(CompressCandidates.pick([candidate("a", 90), candidate("b", 70)], under: input) == nil)
    }

    @Test func anEmptyFileIsNoCandidate() {
        #expect(CompressCandidates.pick([candidate("a", 0)], under: 100) == nil)
        #expect(CompressCandidates.pick([], under: 100) == nil)
    }
}
