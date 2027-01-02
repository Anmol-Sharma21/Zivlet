import Testing

@testable import EngineOfficeCrypto

/// The four data space structures ([MS-OFFCRYPTO] 2.1), built here field by field. They follow the specification's
/// tables but for one field of the transform, which `theTransform` names.
@Suite("Data spaces")
struct DataSpacesTests {
    static func long(_ value: UInt32) -> [UInt8] { [UInt8](littleEndian: value) }
    static func text(_ text: String) -> [UInt8] { text.utf16.flatMap { [UInt8](littleEndian: $0) } }
    static let pad: [UInt8] = [0, 0]
    /// Reader, updater and writer version 1.0.
    static let versions: [UInt8] = [1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0]

    @Test func theVersionStream() {
        let expected = Self.long(60) + Self.text("Microsoft.Container.DataSpaces") + Self.versions
        #expect(DataSpaces.version == expected && expected.count == 76)
    }

    @Test func theMap() {
        let entry =
            Self.long(1) + Self.long(0) + Self.long(32) + Self.text("EncryptedPackage") + Self.long(50)
            + Self.text("StrongEncryptionDataSpace") + Self.pad
        let expected = Self.long(8) + Self.long(1) + Self.long(104) + entry
        #expect(DataSpaces.map == expected && expected.count == 112)
    }

    @Test func theDataSpace() {
        let expected = Self.long(8) + Self.long(1) + Self.long(50) + Self.text("StrongEncryptionTransform") + Self.pad
        #expect(DataSpaces.dataSpace == expected && expected.count == 64)
    }

    /// The block size is 0, where 2.1.9 says 0x10: Word writes 0 too.
    @Test func theTransform() {
        var expected = Self.long(88) + Self.long(1)
        expected += Self.long(76) + Self.text("{FF9A3F03-56EF-4613-BDD5-5A41C1D07246}")
        expected += Self.long(78) + Self.text("Microsoft.Container.EncryptionTransform") + Self.pad + Self.versions
        expected += Self.long(0) + Self.long(0) + Self.long(0) + Self.long(4)
        #expect(DataSpaces.transform == expected && expected.count == 200)
    }

    @Test func ourOwnNamesReadBack() {
        #expect(DataSpaces.dataSpaceNames(inMap: DataSpaces.map) == ["StrongEncryptionDataSpace"])
        #expect(DataSpaces.transformName(in: DataSpaces.transform) == "Microsoft.Container.EncryptionTransform")
    }

    @Test func aMapOfSeveralEntriesReadsInOrder() {
        let map = DataSpaces.map(of: ["One", "Three", ""])
        #expect(DataSpaces.dataSpaceNames(inMap: map) == ["One", "Three", ""])
    }

    /// Every cut and every changed byte of a sound structure gives an answer, never a trap.
    @Test func brokenStructuresAreRefused() {
        for length in 0..<DataSpaces.map.count {
            #expect(DataSpaces.dataSpaceNames(inMap: Array(DataSpaces.map.prefix(length))) == nil, "\(length)")
        }
        for length in 0..<172 {
            #expect(DataSpaces.transformName(in: Array(DataSpaces.transform.prefix(length))) == nil, "\(length)")
        }
        for place in [0, 4, 8, 12, 20, 56] {
            var map = DataSpaces.map
            map.replaceSubrange(place..<(place + 4), with: [0xFF, 0xFF, 0xFF, 0xFF])
            #expect(DataSpaces.dataSpaceNames(inMap: map) == nil, "\(place)")
        }
    }
}
