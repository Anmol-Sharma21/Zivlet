import Foundation
import OfficeTestSupport
import TestSupport
import Testing

@testable import EngineOfficeCrypto

/// Random damage to sound containers: every file gets an answer, and a file that opens all the same gives
/// the package that was locked, byte for byte. The random seed is new on every run; a failure names it, and after a
/// trap it is in the folder `zivlet-cfb-seed-…` that the run leaves in the temporary directory.
@Suite("Container mutations")
struct CFBMutationTests {
    /// One to eight changed bytes, or for one in ten a cut. Half the changes aim at the header and the tables, which
    /// are a small part of a large file.
    static func mutated(_ seed: FuzzTarget.Seed, using random: inout SplitMix64) -> [UInt8] {
        let bytes = seed.bytes
        if Int.random(in: 0..<10, using: &random) == 0 {
            return Array(bytes.prefix(Int.random(in: 0..<bytes.count, using: &random)))
        }
        let tables = max(0, bytes.count - 16_384)
        return (0..<Int.random(in: 1...8, using: &random)).reduce(into: bytes) { changed, _ in
            let place =
                switch Int.random(in: 0..<4, using: &random) {
                case 0: Int.random(in: 0..<CFBHeader.byteCount, using: &random)
                case 1: Int.random(in: tables..<bytes.count, using: &random)
                default: Int.random(in: 0..<bytes.count, using: &random)
                }
            changed[place] = UInt8.random(in: 0...255, using: &random)
        }
    }

    /// What `count` mutations came to.
    private struct Tally {
        var opened = 0
        var refusals: [OfficeCryptoError] = []
        var neverTried = 0
    }

    /// Runs `count` mutations over `seeds` in turn. `package` is what each seed must give when it opens.
    private func tally(
        _ seeds: [FuzzTarget.Seed], count: Int, package: (FuzzTarget.Seed) -> Data
    ) throws -> Tally {
        let number = UInt64.random(in: 0...UInt64.max)
        let note = try TempDir(prefix: "zivlet-cfb-seed")
        try note.file("seed", "\(number) for \(seeds.map(\.name))")
        var random = SplitMix64(seed: number)
        var tally = Tally()
        for round in 0..<count {
            let seed = seeds[round % seeds.count]
            let sink = MemorySink()
            let report = FuzzTarget.examine(Self.mutated(seed, using: &random), into: sink)
            switch report.opening {
            case .success?:
                tally.opened += 1
                #expect(sink.bytes == package(seed), "seed \(number), round \(round): opened as something else")
            case .failure(let error)?:
                tally.refusals.append(error)
                #expect(sink.bytes.isEmpty, "seed \(number), round \(round): refused after \(sink.bytes.count) bytes")
            case nil: tally.neverTried += 1
            }
        }
        return tally
    }

    @Test func theSeedsThemselvesOpenAndHaveFourShapes() throws {
        let seeds = try FuzzTarget.seeds()
        #expect(seeds.map(\.name) == ["tiny", "small-v3", "small-v4", "difat-v3"])
        for seed in seeds {
            let sink = MemorySink()
            let report = FuzzTarget.examine(seed.bytes, into: sink)
            #expect(report.outcome == .agile && sink.bytes == Data(count: seed.packageBytes), "\(seed.name)")
        }
        let headers = try seeds.map { try CFBHeader.parse(Array($0.bytes.prefix(512)), fileBytes: $0.bytes.count) }
        #expect(headers.map(\.version) == [.v3, .v3, .v4, .v3])
        #expect(headers.map(\.difatSectors) == [0, 0, 0, 1])
    }

    /// Some changes touch nothing that is read, some break the password's data, most break the HMAC or the tables.
    @Test func twoThousandMutationsOfSmallContainers() throws {
        let tally = try tally(Array(FuzzTarget.seeds().prefix(3)), count: 2_000) { Data(count: $0.packageBytes) }
        #expect(tally.opened > 0 && tally.neverTried > 0)
        #expect(tally.refusals.contains(.integrityFailed) && tally.refusals.contains(.wrongPassword))
    }

    @Test func twoHundredMutationsOfAContainerWithDIFAT() throws {
        let tally = try tally(Array(FuzzTarget.seeds().suffix(1)), count: 200) { Data(count: $0.packageBytes) }
        #expect(tally.refusals.contains(.integrityFailed) && tally.neverTried > 0)
    }

    /// Office 2007's encryption. A file that opens may differ in the fields a ZIP reader ignores, a date for
    /// example, so its largest part is compared, not all its bytes.
    @Test func mutationsOfAnOffice2007Container() throws {
        let dir = try TempDir()
        let package = OOXMLFixtures.docx.package(.small)
        let url = try TestContainer.standard(package, SecureBytes([]), in: dir)
        let bytes = [UInt8](try Data(contentsOf: url))
        let seed = FuzzTarget.Seed(name: "office-2007", bytes: bytes, packageBytes: package.count)
        var random = SplitMix64(seed: .random(in: 0...UInt64.max))
        var refused = 0
        for round in 0..<100 {
            let sink = MemorySink()
            switch FuzzTarget.examine(Self.mutated(seed, using: &random), into: sink).opening {
            case .success?:
                let blob = (package.count - 160_000)..<(package.count - 1_000)
                #expect(sink.bytes[blob] == package[blob], "round \(round)")
            case .failure(.integrityFailed)?:
                refused += 1
                #expect(sink.bytes.isEmpty)
            default: break
            }
        }
        #expect(refused > 0)
    }

    @Test func bytesOfNoShapeAreAnswered() {
        for count in [0, 1, 8, 511, 512, 513, 4_096] {
            #expect(FuzzTarget.run(random(count)) == FuzzTarget.Outcome.notEncryptedPackage.rawValue)
        }
    }
}
