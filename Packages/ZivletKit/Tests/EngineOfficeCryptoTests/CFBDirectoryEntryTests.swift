import Testing

@testable import EngineOfficeCrypto

/// The 128-byte directory entry ([MS-CFB] 2.6).
@Suite("Compound file directory entries")
struct CFBDirectoryEntryTests {
    static func stream(size: UInt64 = 5_000) throws -> CFBDirectoryEntry {
        CFBDirectoryEntry(
            kind: .stream, name: try CFBName("EncryptedPackage"), isRed: true, left: 1, right: 2, start: 9, size: size)
    }

    @Test func aStreamAStorageAndTheRootReadBack() throws {
        let entries = [
            try Self.stream(),
            CFBDirectoryEntry(kind: .storage, name: try CFBName("\u{06}DataSpaces"), child: 4),
            CFBDirectoryEntry(kind: .root, name: try CFBName("Root Entry"), child: 3, start: 12, size: 640),
        ]
        for entry in entries {
            let bytes = entry.encoded()
            #expect(bytes.count == 128)
            #expect(try CFBDirectoryEntry.parse(bytes, version: .v4) == entry)
        }
    }

    @Test func theFieldsLieWhereTheSpecificationPutsThem() throws {
        let bytes = try Self.stream().encoded()
        #expect(Array(bytes[0..<4]) == [0x45, 0, 0x6E, 0])
        #expect(Array(bytes[64..<68]) == [34, 0, 2, 0])
        #expect(Array(bytes[68..<80]) == [1, 0, 0, 0, 2, 0, 0, 0, 0xFF, 0xFF, 0xFF, 0xFF])
        #expect(bytes[80..<116].allSatisfy { $0 == 0 })
        #expect(Array(bytes[116..<128]) == [9, 0, 0, 0, 0x88, 0x13, 0, 0, 0, 0, 0, 0])
    }

    /// Version 3 writers may leave rubbish in the size's high half ([MS-CFB] 2.6.3).
    @Test func version3ReadsOnlyTheLowHalfOfTheSize() throws {
        let bytes = try Self.stream(size: 0x1_0000_0010).encoded()
        #expect(try CFBDirectoryEntry.parse(bytes, version: .v3).size == 16)
        #expect(try CFBDirectoryEntry.parse(bytes, version: .v4).size == 0x1_0000_0010)
    }

    @Test func anUnusedEntryIsZerosWithItsLinksMissing() throws {
        let expected =
            [UInt8](repeating: 0, count: 68) + [UInt8](repeating: 0xFF, count: 12) + [UInt8](repeating: 0, count: 48)
        #expect(CFBDirectoryEntry.unused.encoded() == expected)
        #expect(try CFBDirectoryEntry.parse(expected, version: .v3) == .unused)
    }

    @Test(arguments: [3, 4, 6, 255] as [UInt8])
    func anotherKindIsRefused(_ kind: UInt8) throws {
        var bytes = try Self.stream().encoded()
        bytes[66] = kind
        #expect(throws: CFBError.directoryKind) { try CFBDirectoryEntry.parse(bytes, version: .v3) }
    }

    @Test(arguments: [0, 1, 2, 33, 66, 65_535] as [UInt16])
    func aNameLengthThatCannotBeIsRefused(_ length: UInt16) throws {
        var bytes = try Self.stream().encoded()
        bytes.replaceSubrange(64..<66, with: [UInt8](littleEndian: length))
        #expect(throws: CFBError.name) { try CFBDirectoryEntry.parse(bytes, version: .v3) }
    }

    @Test func aShortEntryIsRefused() throws {
        let bytes = Array(try Self.stream().encoded().prefix(127))
        #expect(throws: CFBError.truncated) { try CFBDirectoryEntry.parse(bytes, version: .v3) }
    }
}
