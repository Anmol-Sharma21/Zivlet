import Foundation
import OfficeTestSupport
import TestSupport
import Testing

@testable import EngineOfficeCrypto

/// What `/usr/bin/file` (libmagic's own compound file reader) says about a file, or nil when the tool is absent.
func libmagic(_ url: URL) throws -> String? {
    guard FileManager.default.isExecutableFile(atPath: "/usr/bin/file") else { return nil }
    let (process, pipe) = (Process(), Pipe())
    process.executableURL = URL(filePath: "/usr/bin/file")
    process.arguments = ["-b", url.path]
    process.standardOutput = pipe
    try process.run()
    let said = try pipe.fileHandleForReading.readToEnd() ?? Data()
    process.waitUntilExit()
    return String(decoding: said, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}

/// The container shapes the writer and the reader are tested on.
enum ContainerShape: CaseIterable, Sendable {
    case miniOnly, smallV3, smallV4, forcedV3WithDIFAT

    var version: CFBVersion { self == .smallV4 ? .v4 : .v3 }

    var largeBytes: Int {
        switch self {
        case .miniOnly: 1_500
        case .smallV3, .smallV4: 160_001
        case .forcedV3WithDIFAT: 38_000_000
        }
    }

    static let info = [UInt8]((0..<1_300).map { UInt8($0 % 251) })
    static let deep = [UInt8]("deep".utf8)

    func large() -> Data { SeededBytes.data(largeBytes, seed: UInt64(largeBytes)) }

    static func tree() throws -> [CFBNode] {
        [
            .largeStream(try CFBName("EncryptedPackage")),
            .stream(try CFBName("EncryptionInfo"), info),
            .stream(try CFBName("Empty"), []),
            .storage(
                try CFBName("\u{06}DataSpaces"),
                [.storage(try CFBName("Inner"), [.stream(try CFBName("Leaf"), deep)])]),
        ]
    }

    /// Writes the shape into `folder` with the large stream in writes of `step` bytes.
    func write(in folder: URL, _ large: Data, step: Int = 4_096) throws -> URL {
        let url = folder.appending(path: "\(self).cfb")
        try Data().write(to: url)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        let writer = CFBWriter(output: FileOutput(handle), version: version)
        try writer.writeAll(large, step: step)
        try writer.finish(root: Self.tree())
        return url
    }
}

extension LargeStreamSink {
    func writeAll(_ data: Data, step: Int = 4_096) throws {
        for start in stride(from: 0, to: data.count, by: step) {
            let piece = [UInt8](data[start..<min(start + step, data.count)])
            try piece.withUnsafeBytes { try write($0) }
        }
    }
}

/// Records every write instead of keeping the bytes.
final class SpyOutput: CFBOutput {
    private(set) var writes: [(offset: Int, count: Int)] = []
    func write(_ bytes: UnsafeRawBufferPointer, at offset: Int) { writes.append((offset, bytes.count)) }
}

@Suite("Compound file writer")
struct CFBWriterTests {
    @Test(arguments: ContainerShape.allCases)
    func libmagicReadsEveryShape(_ shape: ContainerShape) throws {
        let dir = try TempDir()
        let url = try shape.write(in: dir.url, shape.large())
        if let said = try libmagic(url) { #expect(said.contains("CDFV2"), "\(shape): \(said)") }
        let size = try #require(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        #expect(size.isMultiple(of: shape.version.sectorBytes))
    }

    /// The FAT marks its own sectors and the DIFAT's ([MS-CFB] 2.1).
    @Test(arguments: [ContainerShape.smallV3, .forcedV3WithDIFAT])
    func theTablesMarkThemselves(_ shape: ContainerShape) throws {
        let dir = try TempDir()
        let bytes = try Data(contentsOf: shape.write(in: dir.url, shape.large()))
        let header = try CFBHeader.parse([UInt8](bytes.prefix(512)), fileBytes: bytes.count)
        func words(_ sector: UInt32) -> [UInt32] {
            let start = (Int(sector) + 1) * 512
            let raw = [UInt8](bytes[start..<(start + 512)])
            return (0..<128).compactMap { raw.littleEndian(at: $0 * 4) }
        }
        var locations = header.fatLocations.filter { $0 != CFBSector.free }
        var (difat, next) = ([UInt32](), header.firstDIFATSector)
        while next != CFBSector.endOfChain {
            difat.append(next)
            let held = words(next)
            locations += held.dropLast().filter { $0 != CFBSector.free }
            next = held[127]
        }
        #expect(locations.count == Int(header.fatSectors) && difat.count == Int(header.difatSectors))
        #expect((shape == .forcedV3WithDIFAT) == (difat.count == 4))
        let fat = locations.flatMap(words)
        #expect(locations.allSatisfy { fat[Int($0)] == CFBSector.fat })
        #expect(difat.allSatisfy { fat[Int($0)] == CFBSector.difat })
        #expect(fat.filter { $0 == CFBSector.fat }.count == locations.count)
    }

    /// The large stream goes straight out in small pieces, first in the file; the header comes last.
    @Test func theLargeStreamIsWrittenAsItComesAndTheHeaderLast() throws {
        let spy = SpyOutput()
        let writer = CFBWriter(output: spy, version: .v4)
        try writer.writeAll(Data(count: 100_001))
        #expect(spy.writes.allSatisfy { $0.count <= 4_096 } && spy.writes.map(\.count).reduce(0, +) == 100_001)
        #expect(spy.writes.first?.offset == 4_096)
        try writer.finish(root: ContainerShape.tree())
        #expect(spy.writes.last?.offset == 0 && spy.writes.last?.count == 4_096)
        #expect(spy.writes.dropLast().allSatisfy { $0.offset >= 4_096 })
    }

    @Test func aWriteOver4096BytesIsRefused() {
        let writer = CFBWriter(output: SpyOutput(), version: .v3)
        #expect(throws: OfficeCryptoError.container(.streamTooLarge)) {
            try writer.writeAll(Data(count: 4_097), step: 4_097)
        }
    }

    @Test func twoChildrenWithOneNameAreRefused() throws {
        let twins: [CFBNode] = [.stream(try CFBName("Twin"), [1]), .stream(try CFBName("TWIN"), [2])]
        let writer = CFBWriter(output: SpyOutput(), version: .v3)
        #expect(throws: CFBError.name) { try writer.finish(root: twins) }
    }

    /// The bytes given to the sink must belong to exactly one stream of the tree.
    @Test func aLargeStreamWithoutItsNodeIsRefused() throws {
        let writer = CFBWriter(output: SpyOutput(), version: .v3)
        try writer.writeAll(Data(count: 10))
        #expect(throws: CFBError.noSuchStream) { try writer.finish(root: []) }
    }

    @Test func aFileThatCannotBeWrittenSaysSo() throws {
        let dir = try TempDir()
        let url = try dir.file("read-only")
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let writer = CFBWriter(output: FileOutput(handle), version: .v3)
        #expect(throws: OfficeCryptoError.container(.unwritable)) { try writer.writeAll(Data(count: 8_192)) }
    }
}
