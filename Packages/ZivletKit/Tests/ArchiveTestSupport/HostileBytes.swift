import Foundation

/// A tar whose one file is described as a hole (GNU's sparse format 1.0 in a pax header).
public enum SparseTar {
    public static func hole(name: String, size: Int) -> Data {
        let records = [
            "GNU.sparse.major=1", "GNU.sparse.minor=0", "GNU.sparse.name=\(name)", "GNU.sparse.realsize=\(size)",
        ].map(record).joined()
        // One part, empty, at the very end, as GNU tar writes it; the map fills one block.
        let map = Data("1\n\(size)\n0\n".utf8)
        return header("PaxHeaders/\(name)", type: "x", size: records.utf8.count) + padded(Data(records.utf8))
            + header("GNUSparseFile.0/\(name)", type: "0", size: 512) + padded(map) + Data(count: 1024)
    }

    /// "27 path=…\n", where the number counts itself.
    private static func record(_ text: String) -> String {
        var length = text.utf8.count + 3
        while "\(length) \(text)\n".utf8.count != length { length += 1 }
        return "\(length) \(text)\n"
    }

    private static func padded(_ data: Data) -> Data { data + Data(count: (512 - data.count % 512) % 512) }

    private static func header(_ name: String, type: Character, size: Int) -> Data {
        func octal(_ value: Int, _ width: Int) -> String {
            let digits = String(value, radix: 8)
            return String(repeating: "0", count: width - 1 - digits.count) + digits + "\0"
        }
        func field(_ text: String, _ width: Int) -> Data { Data(text.utf8) + Data(count: width - text.utf8.count) }
        let start =
            field(name, 100) + field(octal(0o644, 8) + octal(0, 8) + octal(0, 8), 24)
            + field(octal(size, 12) + octal(1_700_000_000, 12), 24)
        let end = Data("\(type)".utf8) + Data(count: 100) + Data("ustar\u{0}00".utf8) + Data(count: 247)
        let sum = (start + Data(repeating: 32, count: 8) + end).reduce(0) { $0 + Int($1) }
        return start + field(octal(sum, 7) + " ", 8) + end
    }
}

/// An xz file whose header asks for the largest dictionary there is.
public enum XZBytes {
    public struct Unexpected: Error {}

    public static func claimingLargestDictionary(_ file: Data) throws -> Data {
        var bytes = [UInt8](file)
        // After the 12 bytes of the stream header: the block header's size, its flags, then the LZMA2 filter's id 0x21,
        // the size 1 of its properties, and the dictionary's size as a code; a CRC-32 ends the header.
        let start = 12
        let length = (Int(bytes[start]) + 1) * 4
        guard let filter = (start + 2..<start + length - 6).first(where: { bytes[$0] == 0x21 && bytes[$0 + 1] == 1 })
        else { throw Unexpected() }
        bytes[filter + 2] = 40
        let crc = Checksum.crc32(Data(bytes[start..<start + length - 4]))
        for index in 0..<4 { bytes[start + length - 4 + index] = UInt8(truncatingIfNeeded: crc >> (8 * index)) }
        return Data(bytes)
    }
}
