import TestSupport
import Testing

@testable import EngineOfficeCrypto

/// Where each part of a container goes, and how many FAT and DIFAT sectors name them all ([MS-CFB] 2.3, 2.5).
@Suite("Compound file layout")
struct CFBLayoutTests {
    /// Sizes for one container.
    struct Sizes: Sendable {
        let large: Int?
        let small: [Int]
        let entries: Int
    }

    static func randomSizes(_ count: Int, seed: UInt64) -> [Sizes] {
        var random = SplitMix64(seed: seed)
        return (0..<count).map { _ in
            let most = [10_000, 1_000_000, 130_000_000].randomElement(using: &random) ?? 10_000
            return Sizes(
                large: Bool.random(using: &random) ? Int.random(in: 4_096...most, using: &random) : nil,
                small: (0..<Int.random(in: 0...12, using: &random)).map { _ in Int.random(in: 0...4_095, using: &random)
                },
                entries: Int.random(in: 1...200, using: &random))
        }
    }

    /// Adds one sector at a time until the FAT covers every sector and the DIFAT names every FAT sector.
    static func bruteForce(fixed: Int, version: CFBVersion) -> (fat: Int, difat: Int) {
        let perSector = version.sectorBytes / 4
        var (fat, difat) = (0, 0)
        while true {
            if fat * perSector < fixed + fat + difat {
                fat += 1
            } else if 109 + difat * (perSector - 1) < fat {
                difat += 1
            } else {
                return (fat, difat)
            }
        }
    }

    @Test(arguments: CFBVersion.allCases)
    func theTablesCoverEverySectorAndNoMore(_ version: CFBVersion) throws {
        for sizes in Self.randomSizes(300, seed: UInt64(version.rawValue)) {
            let layout = try CFBLayout.plan(
                largeStream: sizes.large, smallStreams: sizes.small, entries: sizes.entries, version: version)
            let expected = Self.bruteForce(fixed: layout.fat.lowerBound, version: version)
            #expect(layout.fat.count == expected.fat && layout.difat.count == expected.difat, "\(sizes)")

            let regions = [
                layout.large, layout.miniStream, layout.miniFAT, layout.directory, layout.fat, layout.difat,
            ]
            #expect(regions.flatMap(Array.init) == Array(0..<layout.sectors), "\(sizes)")
            #expect(layout.large.count * version.sectorBytes >= sizes.large ?? 0)
            #expect(layout.directory.count * version.sectorBytes >= sizes.entries * 128)
            #expect(layout.fileBytes == (1 + layout.sectors) * version.sectorBytes)
        }
    }

    @Test func aLargeVersion3FileNeedsDIFATAndVersion4DoesNot() throws {
        let narrow = try CFBLayout.plan(largeStream: 38_000_000, smallStreams: [900], entries: 9, version: .v3)
        #expect(narrow.fat.count > 109 && narrow.difat.count == 4)
        let wide = try CFBLayout.plan(largeStream: 38_000_000, smallStreams: [900], entries: 9, version: .v4)
        #expect(wide.fat.count == 10 && wide.difat.isEmpty)
    }

    /// The largest stream that goes into version 3 by itself.
    @Test func theLargestOrdinaryVersion3FileNeedsNoDIFAT() throws {
        let layout = try CFBLayout.plan(
            largeStream: OfficeLimits.v3StreamLimit, smallStreams: [4_000], entries: 9, version: .v3)
        #expect(layout.difat.isEmpty)
    }

    @Test func smallStreamsShareMiniSectors() throws {
        let layout = try CFBLayout.plan(largeStream: nil, smallStreams: [1, 0, 64, 65], entries: 5, version: .v3)
        #expect(layout.miniStarts == [0, nil, 1, 2])
        #expect(layout.miniSectors == 4)
        #expect(layout.miniStream == 0..<1 && layout.miniFAT == 1..<2 && layout.directory == 2..<4)
    }

    @Test func aStreamInTheWrongPlaceIsRefused() {
        #expect(throws: CFBError.streamTooLarge) {
            try CFBLayout.plan(largeStream: nil, smallStreams: [4_096], entries: 2, version: .v3)
        }
        #expect(throws: CFBError.unwritable) {
            try CFBLayout.plan(largeStream: 4_095, smallStreams: [], entries: 2, version: .v3)
        }
    }
}
