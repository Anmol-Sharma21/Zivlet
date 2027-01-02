import Foundation
import Testing
import ZivletCore

@testable import EnginePDF

/// The search for the best quality under a size, with made-up sizes.
@Suite("Fitting under a size takes six passes or fewer")
struct FitSearchTests {
    /// Sizes by rung, and the rungs that were tried.
    private final class Encoder {
        let sizes: [Int64]
        private(set) var tried: [Int] = []

        init(_ sizes: [Int64]) { self.sizes = sizes }

        func encode(_ rung: QuartzCompressor.Setting) -> Int64 {
            let index = FitSearch.rungs.firstIndex(of: rung) ?? -1
            tried.append(index)
            return sizes[index]
        }

        func search(_ target: Int64) throws(JobError) -> FitSearch.Outcome {
            try FitSearch.run(target: target) { self.encode($0) }
        }
    }

    private static let monotone: [Int64] = [800, 700, 600, 500, 400, 300, 200, 100]

    @Test func theLadderRunsFromLightToTheSmallest() {
        let ladder = FitSearch.rungs.map { [Double($0.dpi), $0.quality] }
        #expect(
            ladder == [
                [220, 0.85], [180, 0.78], [150, 0.7], [130, 0.62], [110, 0.5], [96, 0.45], [84, 0.4], [72, 0.35],
            ])
        #expect(FitSearch.rungs.first == .light)
    }

    @Test func aTopRungThatFitsEndsTheSearch() throws {
        let encoder = Encoder(Self.monotone)
        #expect(try encoder.search(800) == .fits(FitSearch.rungs[0], byteCount: 800))
        #expect(encoder.tried == [0])
    }

    @Test(arguments: Array(1...7))
    func theLargestSizeUnderTheTargetIsFound(index: Int) throws {
        for target in [Self.monotone[index], Self.monotone[index] + 99] {
            let encoder = Encoder(Self.monotone)
            let found = try encoder.search(target)
            #expect(found == .fits(FitSearch.rungs[index], byteCount: Self.monotone[index]))
            #expect(encoder.tried.count <= 6 && Set(encoder.tried).count == encoder.tried.count)
        }
    }

    @Test func aTargetUnderTheLastRungIsUnreachable() throws {
        let encoder = Encoder(Self.monotone)
        #expect(try encoder.search(99) == .unreachable(smallest: 100))
        #expect(encoder.tried.last == 7 && encoder.tried.count <= 6)
    }

    /// A smaller picture can come out bigger: whatever is found still fits, or the smallest one seen is named.
    @Test func sizesInAnyOrderNeverGiveMoreThanTheTarget() throws {
        var random = SystemRandomNumberGenerator()
        for _ in 0..<500 {
            let sizes = (0..<8).map { _ in Int64.random(in: 1...1_000, using: &random) }
            let target = Int64.random(in: 1...1_000, using: &random)
            let encoder = Encoder(sizes)
            let found = try encoder.search(target)
            let seen = encoder.tried.map { sizes[$0] }
            #expect(encoder.tried.count <= 6)
            switch found {
            case .fits(_, let bytes): #expect(bytes <= target && bytes == seen.filter { $0 <= target }.max())
            case .unreachable(let smallest): #expect(smallest == seen.min() && smallest > target)
            }
        }
    }

    @Test(arguments: [JobError.cancelled, .diskFull])
    func anErrorEndsTheSearch(error: JobError) {
        var passes = 0
        #expect(throws: error) {
            try FitSearch.run(target: 1) { _ throws(JobError) in
                passes += 1
                if passes == 3 { throw error }
                return 500
            }
        }
        #expect(passes == 3)
    }
}
