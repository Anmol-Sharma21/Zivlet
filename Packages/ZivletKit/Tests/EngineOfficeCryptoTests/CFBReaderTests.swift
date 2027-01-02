import Foundation
import OfficeTestSupport
import TestSupport
import Testing

@testable import EngineOfficeCrypto

extension PackageStream {
    /// The rest of the stream, read `step` bytes at a time.
    mutating func readAll(step: Int = 4_096) -> Data {
        var all = Data(capacity: length)
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: step, alignment: 16)
        defer { buffer.deallocate() }
        while case let count = read(into: buffer), count > 0 { all.append(contentsOf: buffer[0..<count]) }
        return all
    }
}

@Suite("Compound file reader")
struct CFBReaderTests {
    @Test(arguments: ContainerShape.allCases)
    func whatTheWriterWroteReadsBack(_ shape: ContainerShape) throws {
        let dir = try TempDir()
        let large = shape.large()
        let reader = try CFBReader(mapping: shape.write(in: dir.url, large))

        var cursor = try reader.largeStream(at: ["EncryptedPackage"])
        #expect(cursor.length == large.count)
        #expect(cursor.readAll() == large)
        #expect(try reader.smallStream(at: ["EncryptionInfo"]) == ContainerShape.info)
        #expect(try reader.smallStream(at: ["Empty"]) == [])
        #expect(try reader.smallStream(at: ["\u{06}DataSpaces", "Inner", "Leaf"]) == ContainerShape.deep)
        #expect(reader.entry(at: ["\u{06}DataSpaces"])?.kind == .storage)
    }

    @Test func aStreamOneByteOverTheVersion3LimitGoesThroughVersion4() throws {
        let dir = try TempDir()
        let url = dir.url.appending(path: "wide.cfb")
        try Data().write(to: url)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        let bytes = Data((0..<6_000_001).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let writer = CFBWriter(output: FileOutput(handle), version: .forStream(bytes: bytes.count))
        try writer.writeAll(bytes)
        try writer.finish(root: [.largeStream(try CFBName("EncryptedPackage"))])
        let reader = try CFBReader(mapping: url)
        #expect(reader.version == .v4)
        var cursor = try reader.largeStream(at: ["EncryptedPackage"])
        #expect(cursor.readAll() == bytes)
    }

    /// The hand-made file shares no code with our writer.
    @Test func aFileLaidOutByHandOpens() throws {
        let reader = try CFBReader(bytes: HostileCFB.file())
        var big = try reader.largeStream(at: ["Big"])
        #expect(big.readAll(step: 77) == Data(HostileCFB.big))
        var small = try reader.largeStream(at: ["Small"])
        #expect(small.readAll(step: 3) == Data(HostileCFB.small))
        #expect(try reader.smallStream(at: ["Big"]) == HostileCFB.big)
        #expect(try reader.smallStream(at: ["folder", "LEAF"]) == [])
    }

    @Test func theCursorGivesRangesInOrderWithoutCopying() throws {
        var cursor = try CFBReader(bytes: HostileCFB.file()).largeStream(at: ["Big"])
        #expect(cursor.nextRange(limit: 100) == 512..<612)
        // Neighbouring sectors come as one range.
        #expect(cursor.nextRange(limit: 1_000_000) == 612..<5_512)
        #expect(cursor.nextRange(limit: 100) == nil)
    }

    @Test func version3IgnoresTheHighHalfOfASize() throws {
        let reader = try CFBReader(bytes: HostileCFB.fileWithHighSizeBits())
        #expect(try reader.largeStream(at: ["Big"]).length == 5_000)
    }

    @Test func aMissingStreamOrAStorageIsNoStream() throws {
        let reader = try CFBReader(bytes: HostileCFB.file())
        #expect(reader.entry(at: ["Nothing"]) == nil && reader.entry(at: []) == nil)
        #expect(reader.entry(at: ["Big", "Leaf"]) == nil && reader.entry(at: ["a/b"]) == nil)
        for path in [["Nothing"], ["Folder"], ["Folder", "Nothing"]] {
            #expect(throws: CFBError.noSuchStream) { try reader.smallStream(at: path) }
            #expect(throws: CFBError.noSuchStream) { try reader.largeStream(at: path) }
        }
    }

    @Test func aStreamTooLargeToReadWholeIsRefused() throws {
        let dir = try TempDir()
        let shape = ContainerShape.smallV3
        let reader = try CFBReader(mapping: shape.write(in: dir.url, shape.large()))
        #expect(throws: CFBError.streamTooLarge) { try reader.smallStream(at: ["EncryptedPackage"]) }
    }
}
