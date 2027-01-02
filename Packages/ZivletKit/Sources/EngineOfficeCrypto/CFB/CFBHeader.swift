/// The two container versions: 512-byte sectors, or 4,096-byte ones.
enum CFBVersion: UInt16, Sendable, CaseIterable {
    case v3 = 3
    case v4 = 4

    var sectorShift: UInt16 { self == .v3 ? 9 : 12 }
    var sectorBytes: Int { 1 << Int(sectorShift) }

    /// The version for an `EncryptedPackage` stream of `bytes` bytes.
    static func forStream(bytes: Int) -> CFBVersion { bytes <= OfficeLimits.v3StreamLimit ? .v3 : .v4 }
}

/// The sector numbers with a meaning of their own, and the sizes both versions share ([MS-CFB] 2.1, 2.2).
enum CFBSector {
    static let difat: UInt32 = 0xFFFF_FFFC
    static let fat: UInt32 = 0xFFFF_FFFD
    static let endOfChain: UInt32 = 0xFFFF_FFFE
    static let free: UInt32 = 0xFFFF_FFFF
    /// A directory entry's missing link.
    static let noStream: UInt32 = 0xFFFF_FFFF

    static let miniShift: UInt16 = 6
    static let miniBytes = 64
    /// Streams below this size lie in the mini stream.
    static let miniStreamCutoff = 4_096
}

/// The header of a compound file ([MS-CFB] 2.2).
struct CFBHeader: Equatable, Sendable {
    static let byteCount = 512
    static let signature: [UInt8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]
    /// How many FAT sectors the header itself can name; the DIFAT sectors name the rest.
    static let fatLocationCount = 109

    let version: CFBVersion
    /// Version 4 only; zero in version 3.
    let directorySectors: UInt32
    let fatSectors: UInt32
    let firstDirectorySector: UInt32
    let firstMiniFATSector: UInt32
    let miniFATSectors: UInt32
    let firstDIFATSector: UInt32
    let difatSectors: UInt32
    /// Always 109 places, the unused ones `CFBSector.free`.
    let fatLocations: [UInt32]

    init(
        version: CFBVersion, directorySectors: UInt32, fatSectors: UInt32, firstDirectorySector: UInt32,
        firstMiniFATSector: UInt32, miniFATSectors: UInt32, firstDIFATSector: UInt32, difatSectors: UInt32,
        fatLocations: [UInt32]
    ) {
        self.version = version
        self.directorySectors = version == .v3 ? 0 : directorySectors
        self.fatSectors = fatSectors
        self.firstDirectorySector = firstDirectorySector
        self.firstMiniFATSector = firstMiniFATSector
        self.miniFATSectors = miniFATSectors
        self.firstDIFATSector = firstDIFATSector
        self.difatSectors = difatSectors
        let named = fatLocations.prefix(Self.fatLocationCount)
        self.fatLocations = named + [UInt32](repeating: CFBSector.free, count: Self.fatLocationCount - named.count)
    }

    /// Where each field lies.
    private enum Offset {
        static let minorVersion = 24
        static let majorVersion = 26
        static let byteOrder = 28
        static let sectorShift = 30
        static let miniShift = 32
        static let directorySectors = 40
        static let fatSectors = 44
        static let firstDirectorySector = 48
        static let miniStreamCutoff = 56
        static let firstMiniFATSector = 60
        static let miniFATSectors = 64
        static let firstDIFATSector = 68
        static let difatSectors = 72
        static let fatLocations = 76
    }

    private static let minorVersion: UInt16 = 0x003E
    private static let byteOrderMark: UInt16 = 0xFFFE
}

extension CFBHeader {
    /// Reads the header from a file's first bytes. `fileBytes` is the whole file's size: no count in the header may
    /// name more sectors than it holds.
    static func parse(_ bytes: [UInt8], fileBytes: Int) throws(CFBError) -> CFBHeader {
        guard bytes.starts(with: signature) else { throw .notCompoundFile }
        guard bytes.count >= byteCount else { throw .truncated }
        func short(_ offset: Int) -> UInt16 { bytes.littleEndian(at: offset) ?? 0 }
        func long(_ offset: Int) -> UInt32 { bytes.littleEndian(at: offset) ?? 0 }

        guard short(Offset.byteOrder) == byteOrderMark else { throw .byteOrder }
        guard let version = CFBVersion(rawValue: short(Offset.majorVersion)) else { throw .version }
        guard short(Offset.sectorShift) == version.sectorShift else { throw .sectorSize }
        guard short(Offset.miniShift) == CFBSector.miniShift else { throw .miniSectorSize }
        guard long(Offset.miniStreamCutoff) == UInt32(CFBSector.miniStreamCutoff) else { throw .miniStreamCutoff }
        guard fileBytes >= version.sectorBytes else { throw .truncated }

        let header = CFBHeader(
            version: version, directorySectors: long(Offset.directorySectors), fatSectors: long(Offset.fatSectors),
            firstDirectorySector: long(Offset.firstDirectorySector),
            firstMiniFATSector: long(Offset.firstMiniFATSector), miniFATSectors: long(Offset.miniFATSectors),
            firstDIFATSector: long(Offset.firstDIFATSector), difatSectors: long(Offset.difatSectors),
            fatLocations: (0..<fatLocationCount).map { long(Offset.fatLocations + $0 * 4) })
        let sectors = sectorCount(fileBytes: fileBytes, version: version)
        let counts = [header.directorySectors, header.fatSectors, header.miniFATSectors, header.difatSectors]
        guard counts.allSatisfy({ Int($0) <= sectors }) else { throw .sectorCount }
        return header
    }

    /// How many whole sectors follow the header's own.
    static func sectorCount(fileBytes: Int, version: CFBVersion) -> Int {
        max(0, fileBytes / version.sectorBytes - 1)
    }

    /// The header's whole sector: 512 bytes, or 4,096 with zeros after the first 512.
    func encoded() -> [UInt8] {
        var bytes = Self.signature + [UInt8](repeating: 0, count: 16)
        for value in [
            Self.minorVersion, version.rawValue, Self.byteOrderMark, version.sectorShift, CFBSector.miniShift,
        ] {
            bytes += [UInt8](littleEndian: value)
        }
        bytes += [UInt8](repeating: 0, count: 6)
        let transactionSignature: UInt32 = 0
        for value in [
            directorySectors, fatSectors, firstDirectorySector, transactionSignature,
            UInt32(CFBSector.miniStreamCutoff), firstMiniFATSector, miniFATSectors, firstDIFATSector, difatSectors,
        ] + fatLocations {
            bytes += [UInt8](littleEndian: value)
        }
        return bytes.padded(to: version.sectorBytes)
    }
}
