/// One 128-byte entry of the directory ([MS-CFB] 2.6): a stream, a storage, the root or an unused place. Class
/// identifiers, state bits and times are written as zeros and not read.
struct CFBDirectoryEntry: Equatable, Sendable {
    static let byteCount = 128

    enum Kind: UInt8, Sendable {
        case unused = 0
        case storage = 1
        case stream = 2
        case root = 5
    }

    let kind: Kind
    /// Nil only for an unused entry.
    let name: CFBName?
    let isRed: Bool
    let left: UInt32
    let right: UInt32
    let child: UInt32
    /// The first sector of a stream, or of the root's mini stream; zero for a storage.
    let start: UInt32
    let size: UInt64

    init(
        kind: Kind, name: CFBName?, isRed: Bool = false, left: UInt32 = CFBSector.noStream,
        right: UInt32 = CFBSector.noStream, child: UInt32 = CFBSector.noStream, start: UInt32 = 0, size: UInt64 = 0
    ) {
        (self.kind, self.name, self.isRed) = (kind, name, isRed)
        (self.left, self.right, self.child) = (left, right, child)
        (self.start, self.size) = (start, size)
    }

    static let unused = CFBDirectoryEntry(kind: .unused, name: nil)

    /// Where each field lies.
    private enum Offset {
        static let nameLength = 64
        static let kind = 66
        static let colour = 67
        static let left = 68
        static let right = 72
        static let child = 76
        static let start = 116
        static let size = 120
    }

    /// The class identifier, the state bits and the two times.
    private static let untoldBytes = 36
    private static let nameBytes = 64
    private static let red: UInt8 = 0
    private static let black: UInt8 = 1
}

extension CFBDirectoryEntry {
    /// Reads one entry. Version 3 files count only the low half of the size ([MS-CFB] 2.6.3).
    static func parse(_ bytes: [UInt8], version: CFBVersion) throws(CFBError) -> CFBDirectoryEntry {
        guard bytes.count == byteCount else { throw .truncated }
        guard let kind = Kind(rawValue: bytes[Offset.kind]) else { throw .directoryKind }
        guard kind != .unused else { return .unused }
        func long(_ offset: Int) -> UInt32 { bytes.littleEndian(at: offset) ?? 0 }

        let size: UInt64 = version == .v3 ? UInt64(long(Offset.size)) : bytes.littleEndian(at: Offset.size) ?? 0
        return CFBDirectoryEntry(
            kind: kind, name: try parseName(bytes), isRed: bytes[Offset.colour] == red, left: long(Offset.left),
            right: long(Offset.right), child: long(Offset.child), start: long(Offset.start), size: size)
    }

    /// The name's length counts bytes, with its two-byte terminator.
    private static func parseName(_ bytes: [UInt8]) throws(CFBError) -> CFBName {
        let length = Int(bytes.littleEndian(UInt16.self, at: Offset.nameLength) ?? 0)
        guard length.isMultiple(of: 2), (4...nameBytes).contains(length) else { throw .name }
        let units: [UInt16] = (0..<(length / 2 - 1)).map { bytes.littleEndian(at: $0 * 2) ?? 0 }
        return try CFBName(units: units)
    }

    func encoded() -> [UInt8] {
        let units = name?.units ?? []
        let nameLength = UInt16(name == nil ? 0 : (units.count + 1) * 2)
        let colour = isRed || kind == .unused ? Self.red : Self.black
        var bytes = units.flatMap { [UInt8](littleEndian: $0) }.padded(to: Self.nameBytes)
        bytes += [UInt8](littleEndian: nameLength) + [kind.rawValue, colour]
        bytes += [left, right, child].flatMap { [UInt8](littleEndian: $0) }
        bytes += [UInt8](repeating: 0, count: Self.untoldBytes)
        return bytes + [UInt8](littleEndian: start) + [UInt8](littleEndian: size)
    }
}
