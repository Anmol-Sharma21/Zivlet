import Testing

@testable import EngineOfficeCrypto

/// The 512-byte compound file header ([MS-CFB] 2.2): what we write reads back, and each malformed field is refused.
@Suite("Compound file header")
struct CFBHeaderTests {
    /// A header that fits a file of `sectors` sectors.
    static func header(_ version: CFBVersion) -> CFBHeader {
        CFBHeader(
            version: version, directorySectors: version == .v4 ? 1 : 0, fatSectors: 2, firstDirectorySector: 7,
            firstMiniFATSector: 6, miniFATSectors: 1, firstDIFATSector: CFBSector.endOfChain, difatSectors: 0,
            fatLocations: [8, 9])
    }

    static let fileBytes = 40_960

    @Test(arguments: CFBVersion.allCases)
    func whatWeWriteReadsBack(_ version: CFBVersion) throws {
        let header = Self.header(version)
        let bytes = header.encoded()
        #expect(bytes.count == version.sectorBytes)
        #expect(try CFBHeader.parse(bytes, fileBytes: Self.fileBytes) == header)
        #expect(bytes[512...].allSatisfy { $0 == 0 })
    }

    @Test func theFixedFieldsAreTheSpecifications() {
        let bytes = Self.header(.v3).encoded()
        #expect(Array(bytes[0..<8]) == [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1])
        #expect(Array(bytes[8..<24]) == [UInt8](repeating: 0, count: 16))
        #expect(Array(bytes[24..<34]) == [0x3E, 0, 3, 0, 0xFE, 0xFF, 9, 0, 6, 0])
        #expect(Array(bytes[34..<44]) == [UInt8](repeating: 0, count: 10))
        #expect(Array(bytes[56..<60]) == [0, 0x10, 0, 0])
        #expect(Array(bytes[84..<88]) == [0xFF, 0xFF, 0xFF, 0xFF])
    }

    /// One changed field, and the error it must give.
    struct Malformed: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let version: CFBVersion
        let offset: Int
        let bytes: [UInt8]
        let error: CFBError

        init(_ name: String, _ version: CFBVersion = .v3, at offset: Int, _ bytes: [UInt8], _ error: CFBError) {
            (testDescription, self.version, self.offset, self.bytes, self.error) = (name, version, offset, bytes, error)
        }
    }

    static let malformed: [Malformed] = [
        Malformed("signature", at: 0, [0x50, 0x4B], .notCompoundFile),
        Malformed("byte order", at: 28, [0xFF, 0xFE], .byteOrder),
        Malformed("v3 with 4,096-byte sectors", at: 30, [12, 0], .sectorSize),
        Malformed("v4 with 512-byte sectors", .v4, at: 30, [9, 0], .sectorSize),
        Malformed("major version 5", at: 26, [5, 0], .version),
        Malformed("mini sector shift 7", at: 32, [7, 0], .miniSectorSize),
        Malformed("mini stream cutoff 8,192", at: 56, [0, 0x20, 0, 0], .miniStreamCutoff),
        Malformed("FAT count past the file", at: 44, [0, 1, 0, 0], .sectorCount),
        Malformed("FAT count 0xFFFFFFFF", at: 44, [0xFF, 0xFF, 0xFF, 0xFF], .sectorCount),
        Malformed("mini FAT count past the file", at: 64, [0, 1, 0, 0], .sectorCount),
        Malformed("DIFAT count past the file", at: 72, [0, 1, 0, 0], .sectorCount),
        Malformed("v4 directory count past the file", .v4, at: 40, [0, 1, 0, 0], .sectorCount),
    ]

    @Test(arguments: malformed)
    func aMalformedFieldIsRefused(_ sample: Malformed) {
        var bytes = Self.header(sample.version).encoded()
        bytes.replaceSubrange(sample.offset..<(sample.offset + sample.bytes.count), with: sample.bytes)
        #expect(throws: sample.error) { try CFBHeader.parse(bytes, fileBytes: Self.fileBytes) }
    }

    @Test func version3IgnoresItsDirectoryCount() throws {
        var bytes = Self.header(.v3).encoded()
        bytes.replaceSubrange(40..<44, with: [0xFF, 0xFF, 0, 0])
        #expect(try CFBHeader.parse(bytes, fileBytes: Self.fileBytes) == Self.header(.v3))
    }

    @Test func aFileShorterThanOneSectorIsRefused() {
        let short = Array(Self.header(.v3).encoded().prefix(511))
        #expect(throws: CFBError.truncated) { try CFBHeader.parse(short, fileBytes: 511) }
        let wide = Array(Self.header(.v4).encoded().prefix(512))
        #expect(throws: CFBError.truncated) { try CFBHeader.parse(wide, fileBytes: 4_095) }
        #expect(throws: CFBError.notCompoundFile) { try CFBHeader.parse([], fileBytes: 0) }
    }
}
