import Foundation
import Testing

@testable import ZivletEngineKit

@Suite("Store or deflate")
struct StoreHeuristicTests {
    private static let zeros = Data(count: 65_536)
    private static func noise(_ count: Int) -> Data {
        var random = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &random) })
    }

    @Test(arguments: [
        "a.jpg", "a.JPEG", "a.heic", "a.png", "a.webp", "a.mp4", "a.mov", "a.m4a", "a.zip", "a.7z", "a.docx",
        "a.xlsx", "a.pptx", "a.pdf",
    ])
    func packedFormatsAreStoredWhateverTheSampleSays(name: String) {
        #expect(StoreHeuristic.shouldStore(name: name, sample: Self.zeros))
    }

    @Test func theSampleDecidesForOtherFiles() {
        let text = Data(String(repeating: "All work and no play. ", count: 3_000).utf8)
        #expect(!StoreHeuristic.shouldStore(name: "a.bin", sample: Self.zeros))
        #expect(!StoreHeuristic.shouldStore(name: "a.txt", sample: text))
        #expect(!StoreHeuristic.shouldStore(name: "noextension", sample: text.prefix(50)))
        #expect(StoreHeuristic.shouldStore(name: "a.bin", sample: Self.noise(65_536)))
        #expect(StoreHeuristic.shouldStore(name: "noextension", sample: Self.noise(4_096)))
        #expect(StoreHeuristic.shouldStore(name: "empty.txt", sample: Data()))
    }

    /// Every byte value is equally common here, and it still packs to almost nothing.
    @Test func repeatedNoiseIsDeflated() {
        let block = Self.noise(1_024)
        let repeated = (0..<64).reduce(into: Data()) { data, _ in data.append(block) }
        #expect(!StoreHeuristic.shouldStore(name: "a.bin", sample: repeated))
    }

    @Test func onlyTheFirst64KilobytesCount() {
        #expect(StoreHeuristic.sampleBytes == 65_536)
        #expect(StoreHeuristic.shouldStore(name: "a.bin", sample: Self.noise(65_536) + Data(count: 1_000_000)))
    }
}
