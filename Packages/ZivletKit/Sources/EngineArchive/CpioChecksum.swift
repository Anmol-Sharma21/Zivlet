import ZivletCore

/// The one kind of cpio that has a checksum for each file, "070702", which libarchive reads past.
enum CpioChecksum {
    private static let magic = Array("070702".utf8)
    /// Eight hexadecimal digits, the last of the header's fields.
    private static let place = 102
    private static let digits = 8

    /// What the header at `start` says of the file's data.
    static func expected(_ file: Int32, headerAt start: Int64) -> EntryCheck.Expected {
        let header = RarBlocks.bytes(file, start, place + digits)
        guard header.starts(with: magic),
            let sum = UInt32(String(decoding: header.dropFirst(place), as: UTF8.self), radix: 16)
        else { return .unknown }
        return .sum(sum)
    }
}
