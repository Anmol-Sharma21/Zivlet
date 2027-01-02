import Foundation

/// RAR archives of versions 1.5 to 4, with stored files, from RARLAB's old "technote.txt".
public enum RAR4Writer {
    /// A file, or the part of one that is in a volume.
    public struct Part: Sendable {
        let name: String
        let data: Data
        let whole: Data
        let isContinued: Bool
        let continues: Bool

        public init(_ name: String, _ data: Data) {
            self.init(name, data, of: data, isContinued: false, continues: false)
        }

        public init(_ name: String, _ data: Data, of whole: Data, isContinued: Bool, continues: Bool) {
            self.name = name
            self.data = data
            self.whole = whole
            self.isContinued = isContinued
            self.continues = continues
        }

        /// `data` in `count` parts of about the same size.
        public static func split(_ name: String, _ data: Data, count: Int) -> [Part] {
            let size = (data.count + count - 1) / count
            return (0..<count).map { index in
                Part(
                    name, Data(data.dropFirst(index * size).prefix(size)), of: data, isContinued: index > 0,
                    continues: index < count - 1)
            }
        }
    }

    private static let signature = Data([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x00])
    /// Every block may say that data follows it.
    private static let hasData = 0x8000

    /// The end block came with version 3; older archives simply stop.
    public static func archive(_ files: [(name: String, data: Data)], hasEnd: Bool = true) -> Data {
        signature + block(type: 0x73, flags: 0, Data(count: 6))
            + files.reduce(Data()) { $0 + file(Part($1.name, $1.data)) }
            + (hasEnd ? block(type: 0x7B, flags: 0x4000, Data()) : Data())
    }

    /// A file, and a symbolic link whose data is its target, as Unix versions write it.
    public static func link(_ name: String, to target: String, file: (name: String, data: Data)) -> Data {
        signature + block(type: 0x73, flags: 0, Data(count: 6))
            + self.file(Part(name, Data(target.utf8)), mode: 0o120777) + self.file(Part(file.name, file.data))
            + block(type: 0x7B, flags: 0x4000, Data())
    }

    /// One file whose header says that a password locks its data.
    public static func encryptedEntry(_ name: String, _ data: Data) -> Data {
        signature + block(type: 0x73, flags: 0, Data(count: 6)) + file(Part(name, data), flags: 4)
            + block(type: 0x7B, flags: 0x4000, Data())
    }

    /// A set of volumes. Newer programs put each volume's number in its end block.
    public static func volumes(_ volumes: [[Part]], areNumbered: Bool = false) -> [Data] {
        volumes.enumerated().map { index, parts in
            let (isFirst, isLast) = (index == 0, index == volumes.count - 1)
            var number = Data()
            if areNumbered { number.u16(index) }
            return signature + block(type: 0x73, flags: 1 | (isFirst ? 0x100 : 0), Data(count: 6))
                + parts.reduce(Data()) { $0 + file($1) }
                + block(type: 0x7B, flags: 0x4000 | (isLast ? 0 : 1) | (areNumbered ? 8 : 0), number)
        }
    }

    private static func file(_ part: Part, flags: Int = 0, mode: Int = 0o100644) -> Data {
        var fields = Data()
        for value in [part.data.count, part.whole.count] { fields.u32(value) }
        fields.u8(3)  // Made by Unix.
        // A part that goes on in the next volume has its own checksum; the last has the whole file's.
        fields.u32(Checksum.crc32(part.continues ? part.data : part.whole))
        fields.u32(0x5A21_0000)
        fields.u8(29)
        fields.u8(0x30)  // Stored.
        fields.u16(part.name.utf8.count)
        fields.u32(mode)
        let flags = flags | hasData | (part.isContinued ? 1 : 0) | (part.continues ? 2 : 0)
        return block(type: 0x74, flags: flags, fields + Data(part.name.utf8)) + part.data
    }

    private static func block(type: Int, flags: Int, _ fields: Data) -> Data {
        var header = Data()
        header.u8(type)
        header.u16(flags)
        header.u16(7 + fields.count)
        header += fields
        var checksum = Data()
        checksum.u16(Checksum.crc32(header))
        return checksum + header
    }
}
