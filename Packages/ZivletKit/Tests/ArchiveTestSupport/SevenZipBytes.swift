import Foundation

/// Archives with stored files and headers that are not packed, from 7-Zip's public "7zFormat.txt", so that their names
/// can be wrong. For contents and headers of less than 16 KB.
extension SevenZipBytes {
    private enum ID {
        static let end = 0x00, header = 0x01, streams = 0x04, files = 0x05, pack = 0x06, unpack = 0x07, parts = 0x08
        static let size = 0x09, checksum = 0x0A, folder = 0x0B, unpackedSize = 0x0C, count = 0x0D, names = 0x11
    }

    /// Names are UTF-16 code units, which need not be text.
    public static func archive(_ files: [(name: [UInt16], data: Data)]) -> Data {
        let content = files.reduce(Data()) { $0 + $1.data }
        let header = header(files, contentSize: content.count)
        var place = Data()
        place.u64(content.count)
        place.u64(header.count)
        place.u32(Checksum.crc32(header))
        var start = signature
        start.u32(Checksum.crc32(place))
        return start + place + content + header
    }

    private static func header(_ files: [(name: [UInt16], data: Data)], contentSize: Int) -> Data {
        var bytes = Data()
        func add(_ values: Int...) { for value in values { bytes.append(number(value)) } }
        add(ID.header, ID.streams)
        add(ID.pack, 0, 1, ID.size, contentSize, ID.end)
        // One folder with one coder, whose name is one byte long: 0, a plain copy.
        add(ID.unpack, ID.folder, 1, 0, 1, 1, 0, ID.unpackedSize, contentSize, ID.end)
        add(ID.parts, ID.count, files.count, ID.size)
        for file in files.dropLast() { add(file.data.count) }
        add(ID.checksum, 1)
        for file in files { bytes.u32(Checksum.crc32(file.data)) }
        add(ID.end, ID.end)
        var names = Data([0])
        for file in files { for unit in file.name + [0] { names.u16(Int(unit)) } }
        add(ID.files, files.count, ID.names, names.count)
        bytes.append(names)
        add(ID.end, ID.end)
        return bytes
    }

    /// The first byte's leading ones say how many more follow, the lowest first; its other bits are the highest.
    private static func number(_ value: Int) -> Data {
        var bytes = Data()
        switch value {
        case ..<0x80: bytes.u8(value)
        case ..<0x4000:
            bytes.u8(0x80 | value >> 8)
            bytes.u8(value)
        default:
            bytes.u8(0xC0 | value >> 16)
            bytes.u16(value)
        }
        return bytes
    }
}
