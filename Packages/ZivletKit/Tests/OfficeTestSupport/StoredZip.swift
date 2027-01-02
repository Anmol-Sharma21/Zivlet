import Compression
import Foundation

/// A ZIP of stored or deflated parts, which is all an Office package needs to be for these tests: local headers,
/// the central directory and its end record, as APPNOTE.TXT describes them.
public enum StoredZip {
    /// How a writer fills the local headers; the directory always has the sizes.
    public enum LocalHeaders: CaseIterable, Sendable {
        case whole
        /// Flag bit 3: zeros, and the checksum and sizes in a data descriptor after the part (4.3.9).
        case streamed
        /// The sizes in a ZIP64 extra field, whatever they are (4.5.3), as some writers do to be safe.
        case zip64
        /// Both: the extra field is there, empty, and the descriptor's sizes have eight bytes.
        case streamedZip64

        var isStreamed: Bool { self == .streamed || self == .streamedZip64 }
        var isZip64: Bool { self == .zip64 || self == .streamedZip64 }
    }

    public static func archive(
        _ parts: [(name: String, bytes: Data)], deflated: Bool = false, local: LocalHeaders = .whole
    ) -> Data {
        var archive = Data(capacity: parts.reduce(1_024) { $0 + $1.bytes.count + 256 })
        var directory = Data()
        for part in parts {
            let name = Data(part.name.utf8)
            let body = deflated ? deflate(part.bytes) : part.bytes
            let sizes = PartSizes(crc: crc32(part.bytes), stored: body.count, size: part.bytes.count)
            let flags: UInt16 = local.isStreamed ? 8 : 0
            let method: UInt16 = deflated ? 8 : 0
            let fields =
                start(flags, method) + sizes.short + little(UInt16(name.count)) + little(0 as UInt16)
            directory += little(0x0201_4B50 as UInt32) + little(20 as UInt16) + fields
            directory += Data(count: 10) + little(UInt32(archive.count)) + name
            let extra = local.isZip64 ? sizes.extra(isEmpty: local.isStreamed) : Data()
            archive += little(0x0403_4B50 as UInt32) + start(flags, method) + sizes.inLocalHeader(local)
            archive += little(UInt16(name.count)) + little(UInt16(extra.count)) + name + extra + body
            if local.isStreamed { archive += sizes.descriptor(long: local.isZip64) }
        }
        let count = UInt16(parts.count)
        let end =
            little(0x0605_4B50 as UInt32) + Data(count: 4) + little(count) + little(count)
            + little(UInt32(directory.count)) + little(UInt32(archive.count)) + little(0 as UInt16)
        return archive + directory + end
    }

    /// The first fields a local header and a directory entry share: version 2.0, flags, method, 1 January 1980.
    private static func start(_ flags: UInt16, _ method: UInt16) -> Data {
        little(20 as UInt16) + little(flags) + little(method) + little(0 as UInt16) + little(33 as UInt16)
    }

    private struct PartSizes {
        let crc: UInt32
        let stored: Int
        let size: Int

        var short: Data { little(crc) + little(UInt32(stored)) + little(UInt32(size)) }

        func inLocalHeader(_ local: LocalHeaders) -> Data {
            let crc = local.isStreamed ? 0 : crc
            if local.isZip64 { return little(crc) + little(UInt32.max) + little(UInt32.max) }
            return local.isStreamed ? Data(count: 12) : short
        }

        func extra(isEmpty: Bool) -> Data {
            little(1 as UInt16) + little(16 as UInt16) + little(UInt64(isEmpty ? 0 : size))
                + little(UInt64(isEmpty ? 0 : stored))
        }

        func descriptor(long: Bool) -> Data {
            let signature = little(0x0807_4B50 as UInt32)
            return long ? signature + little(crc) + little(UInt64(stored)) + little(UInt64(size)) : signature + short
        }
    }

    /// Raw deflate by the system's encoder; it fails for no bytes at all, whose stream is two fixed ones.
    private static func deflate(_ bytes: Data) -> Data {
        guard !bytes.isEmpty else { return Data([3, 0]) }
        var target = [UInt8](repeating: 0, count: bytes.count + bytes.count / 8 + 1_024)
        let count = bytes.withUnsafeBytes { source in
            source.bindMemory(to: UInt8.self).baseAddress.map {
                compression_encode_buffer(&target, target.count, $0, source.count, nil, COMPRESSION_ZLIB)
            } ?? 0
        }
        return Data(target.prefix(count))
    }

    private static func little<Value: FixedWidthInteger>(_ value: Value) -> Data {
        withUnsafeBytes(of: value.littleEndian) { Data($0) }
    }

    private static let table: [UInt32] = (0..<256).map { index in
        (0..<8).reduce(UInt32(index)) { value, _ in value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1 }
    }

    public static func crc32(_ bytes: Data) -> UInt32 {
        table.withUnsafeBufferPointer { table in
            bytes.withUnsafeBytes { raw in
                var crc = UInt32.max
                for byte in raw { crc = table[Int(UInt8(truncatingIfNeeded: crc) ^ byte)] ^ (crc >> 8) }
                return crc ^ UInt32.max
            }
        }
    }
}
