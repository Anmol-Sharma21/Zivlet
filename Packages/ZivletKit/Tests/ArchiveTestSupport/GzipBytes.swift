import Foundation

/// A gzip member written byte by byte from RFC 1952, in stored blocks, so that a changed byte of the data is still valid
/// Deflate: only the checksum can tell.
public enum GzipBytes {
    /// The fixed header: magic, Deflate, no flags, a date, and "Unix".
    public static let headerCount = 10
    /// Each stored block starts with its type and its length, twice.
    public static let blockHeaderCount = 5
    /// CRC32 and length.
    public static let trailerCount = 8

    public static func member(_ data: Data, modified: Int = 0) -> Data {
        var file = Data([0x1F, 0x8B, 8, 0])
        file.u32(modified)
        file.append(contentsOf: [0, 3])
        let bytes = Data(data)
        let starts = bytes.isEmpty ? [0] : Array(stride(from: 0, to: bytes.count, by: 0xFFFF))
        for start in starts {
            let block = bytes[start..<min(start + 0xFFFF, bytes.count)]
            file.u8(start == starts.last ? 1 : 0)
            file.u16(block.count)
            file.u16(~block.count)
            file.append(block)
        }
        file.u32(Checksum.crc32(bytes))
        file.u32(bytes.count)
        return file
    }
}

extension Data {
    /// The same bytes with one of them changed; a negative place counts from the end.
    public func flipped(at place: Int) -> Data {
        var bytes = Data(self)
        bytes[place < 0 ? bytes.count + place : place] ^= 0x10
        return bytes
    }
}
