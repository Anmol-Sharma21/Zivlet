/// What a RAR says about the contents of one of its files.
struct RarFile {
    /// Nil when the archive does not say.
    let size: Int64?
    /// Packed as it is, without compression.
    let isStored: Bool
    /// The contents' CRC32. Version 5 may hold none, or only a BLAKE2, which Zivlet does not compute.
    let checksum: UInt32?

    private static let checksum4 = 9
    private static let method4 = 18
    private static let stored4: UInt8 = 0x30
    private static let isLarge4: UInt64 = 0x100
    /// Where a large file's block keeps the upper half of its size.
    private static let highSize4 = 29
    private static let hasDate5: UInt64 = 2
    private static let hasChecksum5: UInt64 = 4
    private static let hasNoSize5: UInt64 = 8
    private static let method5: UInt64 = 7 << 7
    private static let numberBytes = 4

    /// What a file's block says; nil when it is cut short. Of a file in several volumes, only the block in the last one
    /// has the checksum of it all.
    init?(_ block: RarBlocks.Block, _ version: RarBlocks.Version) {
        switch version {
        case .four: self.init(version4: block)
        case .five: self.init(version5: block.fields)
        }
    }

    private init?(version4 block: RarBlocks.Block) {
        let fields = Array(block.fields)
        func number(at place: Int) -> UInt64? {
            guard fields.count >= place + Self.numberBytes else { return nil }
            return RarBlocks.number(fields[place..<place + Self.numberBytes])
        }
        let isLarge = block.flags & Self.isLarge4 != 0
        guard let low = number(at: Self.numberBytes), let high = isLarge ? number(at: Self.highSize4) : 0,
            let checksum = number(at: Self.checksum4), fields.count > Self.method4
        else { return nil }
        size = Int64(exactly: high << 32 | low)
        isStored = fields[Self.method4] == Self.stored4
        self.checksum = UInt32(checksum)
    }

    private init?(version5 fields: ArraySlice<UInt8>) {
        var rest = fields
        // Flags, size, attributes, date, checksum, and how it is compressed.
        guard let flags = RarBlocks.variableNumber(&rest), let size = RarBlocks.variableNumber(&rest),
            RarBlocks.variableNumber(&rest) != nil
        else { return nil }
        if flags & Self.hasDate5 != 0 { rest = rest.dropFirst(Self.numberBytes) }
        let checksum = rest.prefix(flags & Self.hasChecksum5 == 0 ? 0 : Self.numberBytes)
        rest = rest.dropFirst(checksum.count)
        guard let compression = RarBlocks.variableNumber(&rest) else { return nil }
        self.size = flags & Self.hasNoSize5 == 0 ? Int64(exactly: size) : nil
        isStored = compression & Self.method5 == 0
        self.checksum = checksum.isEmpty ? nil : UInt32(RarBlocks.number(checksum))
    }
}
