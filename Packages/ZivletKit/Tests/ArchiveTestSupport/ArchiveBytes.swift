import Foundation

/// Little-endian fields and the checksums the hand-made archives need.
extension Data {
    mutating func u64(_ value: Int) { for half in [value, value >> 32] { u32(half) } }
    mutating func u8(_ value: Int) { append(UInt8(truncatingIfNeeded: value)) }
    mutating func u16(_ value: Int) { for shift in [0, 8] { append(UInt8(truncatingIfNeeded: value >> shift)) } }
    mutating func u32(_ value: Int) {
        for shift in [0, 8, 16, 24] { append(UInt8(truncatingIfNeeded: value >> shift)) }
    }
}

public enum Checksum {
    private static let table: [UInt32] = (0..<256).map { byte in
        (0..<8).reduce(UInt32(byte)) { value, _ in value & 1 == 1 ? 0xEDB8_8320 ^ value >> 1 : value >> 1 }
    }

    public static func crc32(_ data: Data) -> Int {
        Int(~data.reduce(UInt32.max) { table[Int(($0 ^ UInt32($1)) & 0xFF)] ^ $0 >> 8 })
    }

    /// CRC-16/ARC, as LHA uses.
    static func crc16(_ data: Data) -> Int {
        Int(
            data.reduce(UInt16(0)) { crc, byte in
                (0..<8).reduce(crc ^ UInt16(byte)) { value, _ in value & 1 == 1 ? 0xA001 ^ value >> 1 : value >> 1 }
            })
    }
}

/// A ZIP written byte by byte from PKWARE's APPNOTE, so that its headers can lie.
public struct ZipBytes: Sendable {
    public struct Entry: Sendable {
        public var name: [UInt8]
        public var payload: Data
        public var method: Int
        public var flags: Int
        public var crc: Int
        /// What the headers claim.
        public var size: Int
        public var externalAttributes = 0o100644 << 16
        /// The central directory points at this entry's local header instead of its own.
        public var sharesLocalHeaderOf: Int?

        public init(_ name: String, _ data: Data, deflated: Bool = false, flags: Int = 0) {
            self.name = Array(name.utf8)
            payload = deflated ? ((try? (data as NSData).compressed(using: .zlib) as Data) ?? data) : data
            method = deflated ? 8 : 0
            self.flags = flags
            crc = Checksum.crc32(data)
            size = data.count
        }

        public static func strong(_ name: String) -> Entry {
            var entry = Entry(name, ZipBytes.strongHeader + Data.noise(64), flags: 1 | 1 << 6)
            entry.size = 60
            return entry
        }
    }

    /// The start of an entry in PKWARE's strong encryption (APPNOTE 7.2): AES-256 with a password.
    private static let strongHeader: Data = {
        var body = Data()
        for value in [3, 0x6610, 256, 1, 16] { body.u16(value) }
        body.append(Data.noise(16))
        body.u32(0)
        body.u16(20)
        body.append(Data.noise(20))
        var header = Data()
        header.u16(16)
        header.append(Data.noise(16))
        header.u32(body.count)
        return header + body
    }()

    public var entries: [Entry]
    /// Bytes put before the archive without telling it, as a self-extracting one has: every offset is too small by this.
    public var prefix = Data()
    /// Adds the ZIP64 records at the end, though nothing needs them.
    public var hasZIP64End = false
    /// Gives where each file is in the ZIP64 part of its record, as programs do that cannot know yet how long a ZIP gets.
    public var hasZIP64Offsets = false
    /// What the end says about the directory, next to the truth.
    public var countError = 0
    public var sizeError = 0

    public init(_ entries: [Entry]) { self.entries = entries }

    public func data() -> Data {
        var file = Data()
        var offsets: [Int] = []
        for entry in entries {
            offsets.append(entry.sharesLocalHeaderOf.map { offsets[$0] } ?? file.count)
            guard entry.sharesLocalHeaderOf == nil else { continue }
            file.u32(0x0403_4B50)
            Self.common(entry, to: &file)
            file.append(contentsOf: entry.name)
            file.append(entry.payload)
        }
        let start = file.count
        for (entry, offset) in zip(entries, offsets) {
            file.u32(0x0201_4B50)
            file.u16(0x031E)  // Made by Unix.
            Self.common(entry, to: &file)
            for _ in 0..<3 { file.u16(0) }
            file.u32(entry.externalAttributes)
            file.u32(hasZIP64Offsets ? 0xFFFF_FFFF : offset)
            file.append(contentsOf: entry.name)
            guard hasZIP64Offsets else { continue }
            // The length of the extra part, which the common fields give as zero.
            let extraLengthAt = file.count - entry.name.count - 16
            file[extraLengthAt] = 12
            file.u16(1)
            file.u16(8)
            file.u64(offset)
        }
        let (size, count) = (file.count - start + sizeError, entries.count + countError)
        if hasZIP64End { Self.zip64End(size: size, start: start, count: count, to: &file) }
        file.u32(0x0605_4B50)
        for value in [0, 0, count, count] { file.u16(value) }
        file.u32(size)
        file.u32(start)
        file.u16(0)
        return prefix + file
    }

    private static func zip64End(size: Int, start: Int, count: Int, to file: inout Data) {
        let end = file.count
        file.u32(0x0606_4B50)
        file.u64(44)
        for value in [45, 45] { file.u16(value) }
        for value in [0, 0] { file.u32(value) }
        for value in [count, count, size, start] { file.u64(value) }
        file.u32(0x0706_4B50)
        file.u32(0)
        file.u64(end)
        file.u32(1)
    }

    private static func common(_ entry: Entry, to file: inout Data) {
        for value in [20, entry.flags, entry.method, 0, 0x5A21] { file.u16(value) }
        for value in [entry.crc, entry.payload.count, entry.size] { file.u32(value) }
        file.u16(entry.name.count)
        file.u16(0)
    }
}
