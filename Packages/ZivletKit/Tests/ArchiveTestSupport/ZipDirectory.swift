import Foundation

/// A ZIP's central directory as it is in the file, read by our own code from PKWARE's APPNOTE.
public struct ZipDirectory: Sendable {
    public struct Entry: Sendable {
        public let name: [UInt8]
        public let flags: Int
        /// 0 stored, 8 deflated, 99 AES.
        public let method: Int
        /// The DOS time of day.
        public let time: Int
        public let crc: Int
        public let packedSize: Int
        public let size: Int
        /// The extra fields by their id.
        public let extras: [Int: Data]
        /// Where the entry's packed bytes are in the file.
        public let payload: Range<Int>
        /// Where its local header is.
        let local: Int
        /// Its record in the central directory.
        let central: Range<Int>

        public var path: String { String(decoding: name, as: UTF8.self) }
        public var isEncrypted: Bool { flags & 1 != 0 }
        public var isUTF8: Bool { flags & 0x0800 != 0 }
    }

    public struct Malformed: Error {}

    public let entries: [Entry]
    public let file: Data

    public init(_ url: URL) throws {
        let bytes = Data(try Data(contentsOf: url))
        func u16(_ at: Int) -> Int { Int(bytes[at]) | Int(bytes[at + 1]) << 8 }
        func u32(_ at: Int) -> Int { u16(at) | u16(at + 2) << 16 }
        guard bytes.count >= 22, let end = (0...bytes.count - 22).last(where: { u32($0) == 0x0605_4B50 }) else {
            throw Malformed()
        }
        var entries: [Entry] = []
        var at = u32(end + 16)
        for _ in 0..<u16(end + 10) {
            guard u32(at) == 0x0201_4B50 else { throw Malformed() }
            let (nameLength, extraLength, local) = (u16(at + 28), u16(at + 30), u32(at + 42))
            let extraStart = at + 46 + nameLength
            var extras: [Int: Data] = [:]
            var field = extraStart
            while field + 4 <= extraStart + extraLength {
                extras[u16(field)] = Data(bytes[field + 4..<field + 4 + u16(field + 2)])
                field += 4 + u16(field + 2)
            }
            let start = local + 30 + u16(local + 26) + u16(local + 28)
            entries.append(
                Entry(
                    name: Array(bytes[at + 46..<extraStart]), flags: u16(at + 8), method: u16(at + 10),
                    time: u16(at + 12),
                    crc: u32(at + 16), packedSize: u32(at + 20), size: u32(at + 24), extras: extras,
                    payload: start..<start + u32(at + 20), local: local,
                    central: at..<extraStart + extraLength + u16(at + 32)))
            at = extraStart + extraLength + u16(at + 32)
        }
        self.entries = entries
        file = bytes
    }

    /// One ZIP with the entries of several, byte for byte: how an archive comes to have more than one password.
    public static func joined(_ urls: [URL]) throws -> Data {
        var (locals, records, count) = (Data(), Data(), 0)
        for zip in try urls.map(ZipDirectory.init) {
            guard let first = zip.entries.first else { continue }
            for entry in zip.entries {
                var offset = Data()
                offset.u32(entry.local + locals.count)
                let record = zip.file[entry.central]
                records += record.prefix(42) + offset + record.dropFirst(46)
            }
            locals += zip.file[..<first.central.lowerBound]
            count += zip.entries.count
        }
        var end = Data()
        end.u32(0x0605_4B50)
        for value in [0, 0, count, count] { end.u16(value) }
        end.u32(records.count)
        end.u32(locals.count)
        end.u16(0)
        return locals + records + end
    }

    /// The same file with every record pointing at the first entry.
    public func sharingTheFirstFile() throws -> Data {
        guard let first = entries.first else { throw Malformed() }
        var bytes = file
        for entry in entries {
            var offset = Data()
            offset.u32(first.local)
            bytes.replaceSubrange(entry.central.lowerBound + 42..<entry.central.lowerBound + 46, with: offset)
        }
        return bytes
    }

    public subscript(_ path: String) -> Entry? { entries.first { $0.path == path } }
}
