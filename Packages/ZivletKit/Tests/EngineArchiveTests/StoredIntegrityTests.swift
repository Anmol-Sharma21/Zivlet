import ArchiveTestSupport
import Foundation
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import EngineArchive

/// A changed byte in a file that an archive holds as it is, with no compression that would trip over it. libarchive
/// compares no checksum for those in a RAR, nor for any file in a cpio. The archives are hand-made, unless it says so.
@Suite struct StoredIntegrityTests {
    typealias Files = [(name: String, data: Data)]

    enum Kind: CaseIterable, CustomTestStringConvertible {
        case rar4, rar5, sevenZip, zip, cab, lha, cpio

        var testDescription: String { "\(format.rawValue)\(self == .rar4 ? "4" : "")" }

        var format: FormatID {
            switch self {
            case .rar4, .rar5: .rar
            case .sevenZip: .sevenZ
            case .zip: .zip
            case .cab: .cab
            case .lha: .lha
            case .cpio: .cpio
            }
        }

        func archive(_ files: Files) -> Data {
            switch self {
            case .rar4: RAR4Writer.archive(files)
            case .rar5: RAR5Writer.archive(files.map { .init($0.name, $0.data) })
            case .sevenZip: SevenZipBytes.archive(files.map { (name: Array($0.name.utf16), data: $0.data) })
            case .zip: ZipBytes(files.map { .init($0.name, $0.data) }).data()
            case .cab: CABWriter.archive(files, hasChecksums: true)
            case .lha: LHAWriter.archive(files)
            case .cpio: CpioWriter.archive(files)
            }
        }
    }

    private static let files: Files = [("a.bin", Data.noise(70_000)), ("b.bin", Data.noise(3_001, seed: 5))]
    private static let damaged = JobError.unsupportedInput(.archiveDamaged)
    private static let uncheckedOne = SkippedItems([.unchecked: 1])
    /// A thousand times "a", and its BLAKE2sp from Python's hashlib.
    private static let text = Data(repeating: UInt8(ascii: "a"), count: 1_000)
    private static let textHash = Data(hex: "7a94f7f080a71fc0590feb107c0093acbae18722569c56a966871961897c715e")

    private let rig: ArchiveRig

    init() throws { rig = try ArchiveRig() }

    /// Where `data` begins in `archive`.
    private func place(of data: Data, in archive: Data) throws -> Int {
        try #require(archive.range(of: data.prefix(32))).lowerBound
    }

    private func expect(_ files: Files, _ skipped: SkippedItems = SkippedItems(), from done: ArchiveRig.Done) throws {
        let found = try DiskItem.all(in: done.output.url).map { [$0.path: $0.data] }
        #expect(found == files.map { [$0.name: $0.data] })
        #expect(done.output.skipped == skipped)
    }

    @Test(arguments: Kind.allCases) func aChangedByteIsDamage(kind: Kind) async throws {
        let whole = kind.archive(Self.files)
        try expect(Self.files, from: try await rig.extract(try rig.file("whole", whole), kind.format))
        for file in Self.files {
            let start = try place(of: file.data, in: whole)
            for place in [0, file.data.count / 2, file.data.count - 1] {
                let source = try rig.file("changed", whole.flipped(at: start + place))
                await #expect(throws: Self.damaged, "\(file.name), byte \(place)") {
                    try await rig.extract(source, kind.format)
                }
            }
        }
    }

    @Test(arguments: [Kind.rar4, .rar5]) func aConversionRefusesItToo(kind: Kind) async throws {
        let whole = kind.archive(Self.files)
        let source = try rig.file("changed", whole.flipped(at: try place(of: Self.files[1].data, in: whole)))
        await #expect(throws: Self.damaged) { try await rig.convert(source, kind.format, to: .zip) }
    }

    @Test(arguments: [Kind.rar4, .rar5]) func aChangedByteInAnyVolumeIsDamage(kind: Kind) async throws {
        let data = Self.files[0].data
        let volumes =
            kind == .rar5
            ? RAR5Writer.volumes("a.bin", data, count: 3)
            : RAR4Writer.volumes(RAR4Writer.Part.split("a.bin", data, count: 3).map { [$0] })
        let set = try volumes.enumerated().map { try rig.file("set.part\($0 + 1).rar", $1) }
        try expect([Self.files[0]], from: try await rig.extract(set[0], .rar, volumes: Array(set.dropFirst())))
        let partSize = (data.count + 2) / 3
        for (index, volume) in volumes.enumerated() {
            let start = try place(of: Data(data.dropFirst(index * partSize)), in: volume)
            _ = try rig.file(set[index].lastPathComponent, volume.flipped(at: start + partSize / 2))
            await #expect(throws: Self.damaged, "volume \(index + 1)") {
                try await rig.extract(set[0], .rar, volumes: Array(set.dropFirst()))
            }
            _ = try rig.file(set[index].lastPathComponent, volume)
        }
    }

    @Test(arguments: Kind.allCases) func emptyFilesAreNeitherDamagedNorUnchecked(kind: Kind) async throws {
        let files: Files = [("a", Data()), ("b", Self.text), ("c", Data())]
        try expect(files, from: try await rig.extract(try rig.file("a", kind.archive(files)), kind.format))
    }

    @Test func anEmptyFileWithoutAChecksumNeedsNone() async throws {
        let rar = try rig.file("a.rar", RAR5Writer.archive([.init("a", check: .none), .init("b", Self.text)]))
        try expect([("a", Data()), ("b", Self.text)], from: try await rig.extract(rar, .rar))
    }

    /// Zivlet opens no RAR with a password, and its checksum may depend on that password. It must not be called damaged.
    @Test(arguments: [RAR4Writer.encryptedEntry("a", text), RAR5Writer.encryptedEntry("a", text)])
    func aStoredFileWithAPasswordIsNotCalledDamaged(archive: Data) async throws {
        let rar = try rig.file("a.rar", archive)
        await #expect(throws: JobError.unsupportedEncryption) { try await rig.extract(rar, .rar) }
        await #expect(throws: JobError.unsupportedEncryption) { try await rig.convert(rar, .rar, to: .zip) }
    }

    @Test(arguments: [RAR5Writer.Check.blake2sp(textHash), .none])
    func aFileThatCannotBeCheckedIsKeptAndCounted(check: RAR5Writer.Check) async throws {
        let rar = try rig.file(
            "a.rar", RAR5Writer.archive([.init("a", Self.text, check: check), .init("b", Self.text)]))
        try expect([("a", Self.text), ("b", Self.text)], Self.uncheckedOne, from: try await rig.extract(rar, .rar))
        #expect(try await rig.convert(rar, .rar, to: .zip).output.skipped == Self.uncheckedOne)
    }

    /// RAR can save a file that is the same as another as a mere reference to it, which libarchive reads as empty.
    @Test func aReferenceToAnotherFileIsNotAnEmptyFile() async throws {
        let rar = try rig.file(
            "a.rar", RAR5Writer.archive([.init("a", Self.text), .init("b", Self.text, link: .reference("a"))]))
        try expect([("a", Self.text)], SkippedItems([.reference: 1]), from: try await rig.extract(rar, .rar))
    }

    /// Behind a program that unpacks it, Zivlet does not look at the archive's blocks. The file comes out empty, and that
    /// is told.
    @Test func norIsOneBehindAProgram() async throws {
        let program = Data("MZ".utf8) + Data(count: 69_998)  // Found only at a multiple of 16.
        let rar = try rig.file(
            "a.rar",
            program + RAR5Writer.archive([.init("a", .noise(9_000)), .init("b", Self.text, link: .reference("a"))]))
        let skipped = try await rig.extract(rar, .rar).output.skipped
        #expect(skipped?[.empty] == 1, "\(String(describing: skipped))")
    }

    /// Two files that RAR compressed, from libarchive's tests (BSD-2-Clause): "test.txt" of its
    /// test_read_format_rar_compress_best.rar with the archive's first and last block, and the whole of its
    /// test_read_format_rar5_compressed.rar. The last bytes of the data may be padding: changed, they change nothing.
    @Test(arguments: [(compressed4, 20, 78..<111), (compressed5, 1_200, 67..<428)])
    func aChangedByteInACompressedFileIsDamage(archive: String, size: Int, data: Range<Int>) async throws {
        func items(_ archive: Data) async throws -> [Data?] {
            let done = try await rig.extract(try rig.file("a.rar", archive), .rar)
            #expect(done.output.skipped == SkippedItems())
            return try DiskItem.all(in: done.output.url).map(\.data)
        }
        let whole = try #require(Data(base64Encoded: archive))
        let contents = try await items(whole)
        #expect(contents.compactMap { $0?.count }.max() == size)
        var refused = 0
        for place in stride(from: data.lowerBound, to: data.upperBound, by: max(1, data.count / 30)) {
            do {
                #expect(try await items(whole.flipped(at: place)) == contents, "byte \(place)")
            } catch {
                #expect(error as? JobError == Self.damaged, "byte \(place)")
                refused += 1
            }
        }
        #expect(refused > 15)
    }

    private static let compressed4 =
        "UmFyIRoHAM+QcwAADQAAAAAAAADlI3QgkDoAIQAAABQAAAADQqLIvmN32j4dNRAApIEAAHRlc3RkaXJcdGVzdC50eHSAzGN32j48afY+pxhz"
        + "75bYSs6dUDNyavYvlSRdDw/014W7AAC/iGf2qf/UxD17AEAHAA=="
    private static let compressed5 =
        "UmFyIRoHAQDz4YLrCwEFBwAGAQGAgIAAicZf2iYCAwvpAgSwCaSDAs1wynyABQEIdGVzdC5iaW4KAxOLV6xb+BitHsr0ZQEnZWBUH1V2Xb+U"
        + "knHJz2WWWQxw2WWTGMWSE4ZCSSThkJCSSSQk45JJIQhJJCEJJJCSSEISEs21b3t9Mw6AfR0Drj+eup/3Qf732vfdea86X+gAQAEAyCCfn49v"
        + "X08vHv7uzr6uno5+Xk4+Lh4N/d3NrZ19bV1NPS0M/NzMrJyMfGxcTDwb+9vLu5uLe2tbSzsrGvrq2rqqmnpaSjoqGgn52cm5mXlpSTSyUjIR"
        + "6FAfjoyKiYc6cNmoaEgoB+fHt6eHZ0c3Jxb21raWdlY2FfXVtZV1VTITf1/I/QJT6JTn+ESXRYowZ5YXajgppimUF+ZC0XadRjLDOMCoR/+g"
        + "lMZpCl9lUKxWVguLAZFoNy4HdeEGwA8xBIyCeZhWNAumoZbYN5uHg4Bgcg+uYROgpnYYDwNt6Hu9h1fQjfxYQI0YMecKHk0Jg2L44OY6HCIE"
        + "qeGFFjtjQ/nxUIBsIQ0IhNIxnJAvJQAdd1ZRAwUEAA=="
}

extension Data {
    /// From two digits a byte.
    fileprivate init(hex: String) {
        let digits = Array(hex.utf8).compactMap { Character(UnicodeScalar($0)).hexDigitValue }
        self.init(stride(from: 0, to: digits.count, by: 2).map { UInt8(digits[$0] * 16 + digits[$0 + 1]) })
    }
}
