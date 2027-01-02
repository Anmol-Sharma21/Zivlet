import Foundation

/// RAR5 archives with stored entries, from RARLAB's public "RAR 5.0 archive format" page.
public enum RAR5Writer {
    public enum Link: Sendable {
        case symlink(String), hardlink(String)
        /// Another file's contents, which RAR can save once.
        case reference(String)
    }
    /// What says whether a file's data is whole.
    public enum Check: Sendable {
        case crc32, blake2sp(Data), none
    }
    public struct Entry: Sendable {
        let name: Data
        let data: Data
        let isFolder: Bool
        let link: Link?
        let check: Check

        public init(
            _ name: String, _ data: Data = Data(), isFolder: Bool = false, link: Link? = nil, check: Check = .crc32
        ) {
            self.init(bytes: Data(name.utf8), data, isFolder: isFolder, link: link, check: check)
        }

        /// A name that need not be text.
        public init(
            bytes name: Data, _ data: Data = Data(), isFolder: Bool = false, link: Link? = nil, check: Check = .crc32
        ) {
            self.name = name
            self.data = data
            self.isFolder = isFolder
            self.link = link
            self.check = check
        }
    }

    private static let signature = Data([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x01, 0x00])
    private static let modified = 1_700_000_000

    public static func archive(_ entries: [Entry]) -> Data {
        signature + block(type: 1, flags: 0, fields: vint(0)) + entries.map { file($0) }.reduce(Data(), +) + end(0)
    }

    /// The first volume of a set: its one file goes on in a volume that is not there.
    public static func firstVolume(_ name: String, _ data: Data) -> Data {
        let half = data.prefix(data.count / 2)
        return signature + block(type: 1, flags: 0, fields: vint(1))
            + file(Entry(name, data), part: Data(half), continues: true) + end(1)
    }

    /// A set with one whole file in each volume.
    public static func volumes(_ files: [(name: String, data: Data)]) -> [Data] {
        files.enumerated().map { index, entry in
            signature + block(type: 1, flags: 0, fields: index == 0 ? vint(1) : vint(3) + vint(index))
                + file(Entry(entry.name, entry.data)) + end(index == files.count - 1 ? 0 : 1)
        }
    }

    /// A set whose one file is spread over `count` volumes of about the same size.
    public static func volumes(_ name: String, _ data: Data, count: Int) -> [Data] {
        let size = (data.count + count - 1) / count
        return (0..<count).map { index in
            let isLast = index == count - 1
            let part = Data(data.dropFirst(index * size).prefix(size))
            // The first volume has no number of its own.
            let main = index == 0 ? vint(1) : vint(3) + vint(index)
            return signature + block(type: 1, flags: 0, fields: main)
                + file(Entry(name, data), part: part, continues: !isLast, continued: index > 0) + end(isLast ? 0 : 1)
        }
    }

    /// Everything after the encryption header is encrypted, names too.
    public static func encryptedHeaders() -> Data {
        var fields = vint(0) + vint(0)
        fields.u8(15)
        fields.append(Data.noise(16))
        return signature + block(type: 4, flags: 0, fields: fields) + Data.noise(256)
    }

    /// One entry whose data is encrypted.
    public static func encryptedEntry(_ name: String, _ data: Data) -> Data {
        var record = vint(1) + vint(0) + vint(0)
        record.u8(15)
        record.append(Data.noise(32))
        let extra = vint(record.count) + record
        return signature + block(type: 1, flags: 0, fields: vint(0)) + file(Entry(name, data), extra: extra) + end(0)
    }

    private static func end(_ flags: Int) -> Data { block(type: 5, flags: 0, fields: vint(flags)) }

    private static func file(
        _ entry: Entry, part: Data? = nil, continues: Bool = false, continued: Bool = false, extra: Data = Data()
    ) -> Data {
        let hasCRC32 = if case .crc32 = entry.check { true } else { false }
        var fields = vint((entry.isFolder ? 1 : 0) | 2 | (hasCRC32 ? 4 : 0)) + vint(entry.data.count)
        fields += vint(entry.isFolder ? 0o040755 : 0o100644)
        fields.u32(modified)
        // A part that goes on in the next volume has its own checksum; the last has the whole file's.
        if hasCRC32 { fields.u32(Checksum.crc32(continues ? part ?? entry.data : entry.data)) }
        fields += vint(0) + vint(1) + vint(entry.name.count) + entry.name
        // A link has the size of what it names, and no data.
        let body = entry.link == nil ? part ?? entry.data : Data()
        return block(
            type: 2, flags: (continues ? 16 : 0) | (continued ? 8 : 0), fields: fields,
            extra: extra + redirection(entry.link) + hash(entry.check), data: body)
    }

    private static func hash(_ check: Check) -> Data {
        guard case .blake2sp(let sum) = check else { return Data() }
        let record = vint(2) + vint(0) + sum
        return vint(record.count) + record
    }

    private static func redirection(_ link: Link?) -> Data {
        let (kind, target): (Int, String)
        switch link {
        case .symlink(let path): (kind, target) = (1, path)
        case .hardlink(let path): (kind, target) = (4, path)
        case .reference(let path): (kind, target) = (5, path)
        case nil: return Data()
        }
        let record = vint(5) + vint(kind) + vint(0) + vint(target.utf8.count) + Data(target.utf8)
        return vint(record.count) + record
    }

    private static func block(type: Int, flags: Int, fields: Data, extra: Data = Data(), data: Data? = nil) -> Data {
        var header = vint(type) + vint(flags | (extra.isEmpty ? 0 : 1) | (data == nil ? 0 : 2))
        if !extra.isEmpty { header += vint(extra.count) }
        if let data { header += vint(data.count) }
        header += fields + extra
        let sized = vint(header.count) + header
        var result = Data()
        result.u32(Checksum.crc32(sized))
        return result + sized + (data ?? Data())
    }

    private static func vint(_ value: Int) -> Data {
        var rest = value
        var bytes = Data()
        repeat {
            bytes.append(UInt8(rest & 0x7F) | (rest > 0x7F ? 0x80 : 0))
            rest >>= 7
        } while rest > 0
        return bytes
    }
}

/// Cabinets with uncompressed files, from Microsoft's MS-CAB.
public enum CABWriter {
    private static let maxBlock = 32_768

    /// A checksum of 0 stands for none.
    public static func archive(_ files: [(name: String, data: Data)], hasChecksums: Bool = false) -> Data {
        let content = files.reduce(Data()) { $0 + $1.data }
        let blocks = stride(from: 0, to: content.count, by: maxBlock).map {
            Data(content[$0..<min($0 + maxBlock, content.count)])
        }
        var list = Data()
        var offset = 0
        for file in files {
            list.u32(file.data.count)
            list.u32(offset)
            for value in [0, 0x5A21, 0, 0xA0] { list.u16(value) }
            list.append(contentsOf: Array(file.name.utf8) + [0])
            offset += file.data.count
        }
        let (headerSize, folderSize) = (36, 8)
        let dataStart = headerSize + folderSize + list.count
        var cab = Data("MSCF".utf8)
        for value in [0, dataStart + blocks.reduce(0) { $0 + 8 + $1.count }, 0, headerSize + folderSize, 0] {
            cab.u32(value)
        }
        cab.append(contentsOf: [3, 1])
        for value in [1, files.count, 0, 0, 0] { cab.u16(value) }
        cab.u32(dataStart)
        cab.u16(blocks.count)
        cab.u16(0)
        cab.append(list)
        for block in blocks {
            var sizes = Data()
            for _ in 0..<2 { sizes.u16(block.count) }
            cab.u32(hasChecksums ? Int(checksum(block) ^ checksum(sizes)) : 0)
            cab += sizes + block
        }
        return cab
    }

    /// Every four bytes as one number, exclusive-or'd; the last few count from the highest.
    private static func checksum(_ bytes: Data) -> UInt32 {
        let whole = bytes.count / 4 * 4
        let words = zip(bytes.prefix(whole), 0...).reduce(UInt32(0)) { $0 ^ UInt32($1.0) << (8 * UInt32($1.1 % 4)) }
        return words ^ bytes.dropFirst(whole).reduce(0) { $0 << 8 | UInt32($1) }
    }
}

/// LHA archives with stored files (`-lh0-`) and level 2 headers.
public enum LHAWriter {
    public static func archive(_ files: [(name: String, data: Data)]) -> Data {
        files.reduce(Data()) { $0 + header($1.name, $1.data) + $1.data } + Data([0])
    }

    private static func header(_ path: String, _ data: Data) -> Data {
        let parts = path.split(separator: "/").map { Data($0.utf8) }
        // The header's own checksum comes first and counts as zero while it is taken.
        var records: [Data] = [Data(count: 3), Data([0x01]) + (parts.last ?? Data())]
        if parts.count > 1 { records.append(Data([0x02]) + parts.dropLast().reduce(Data()) { $0 + $1 + [0xFF] }) }
        var tail = Data()
        for record in records {
            tail.u16(record.count + 2)
            tail.append(record)
        }
        tail.u16(0)
        var fields = Data("-lh0-".utf8)
        for value in [data.count, data.count, 1_700_000_000] { fields.u32(value) }
        fields.append(contentsOf: [0x20, 2])
        fields.u16(Checksum.crc16(data))
        fields.append(UInt8(ascii: "U"))
        var result = Data()
        result.u16(2 + fields.count + tail.count)
        result += fields
        let checksumAt = result.count + 3
        result += tail
        var checksum = Data()
        checksum.u16(Checksum.crc16(result))
        result.replaceSubrange(checksumAt..<checksumAt + 2, with: checksum)
        return result
    }
}

public enum SevenZipBytes {
    static let signature = Data([0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C, 0, 4])
    private static let aes: [UInt8] = [0x06, 0xF1, 0x07, 0x01]

    /// An archive whose one file is packed with AES, as its header says; the data is noise.
    public static func encrypted(_ name: String) -> Data {
        let size: UInt8 = 64
        let packed: [UInt8] = [6, 0, 1, 9, size, 0]
        let coder: [UInt8] = [0x24] + aes + [2, 0x13, 0]
        let folder: [UInt8] = [7, 0x0B, 1, 0, 1] + coder + [0x0C, size, 0]
        var text = Data([0])
        for unit in name.utf16 { text.u16(Int(unit)) }
        text.u16(0)
        let names = [UInt8](text)
        let files: [UInt8] = [5, 1, 0x11, UInt8(names.count)] + names + [0]
        let header = Data([1, 4] + packed + folder + [8, 0, 0] + files + [0])
        var start = Data()
        for value in [Int(size), 0, header.count, 0] { start.u32(value) }
        start.u32(Checksum.crc32(header))
        var result = signature
        result.u32(Checksum.crc32(start))
        return result + start + Data.noise(Int(size)) + header
    }
}
