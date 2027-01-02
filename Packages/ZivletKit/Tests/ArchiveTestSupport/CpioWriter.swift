import Foundation

/// cpio archives in the "newc" form, with a checksum for each file ("070702") or without one ("070701"), from the cpio(5)
/// manual page.
public enum CpioWriter {
    /// Names that share a file have its inode and say how many they are; only the last one has the data.
    public struct Entry: Sendable {
        let name: String
        let data: Data
        let inode: Int
        let links: Int

        public init(_ name: String, _ data: Data = Data(), inode: Int = 0, links: Int = 1) {
            (self.name, self.data, self.inode, self.links) = (name, data, inode, links)
        }
    }

    private static let alignment = 4

    public static func archive(_ files: [(name: String, data: Data)]) -> Data {
        archive(files.map { Entry($0.name, $0.data) })
    }

    public static func archive(_ entries: [Entry], hasChecksums: Bool = true) -> Data {
        let magic = hasChecksums ? "070702" : "070701"
        return entries.reduce(Data()) { $0 + entry($1, magic, mode: 0o100644) }
            + entry(Entry("TRAILER!!!"), magic, mode: 0)
    }

    private static func entry(_ entry: Entry, _ magic: String, mode: Int) -> Data {
        let sum = entry.data.reduce(UInt32(0)) { $0 &+ UInt32($1) }
        // Inode, mode, owner, group, links, date, size, four device numbers, the name's size, checksum.
        let fields = [
            entry.inode, mode, 0, 0, entry.links, 1_700_000_000, entry.data.count, 0, 0, 0, 0,
            entry.name.utf8.count + 1, magic == "070702" ? Int(sum) : 0,
        ]
        let header = magic + fields.map { String(format: "%08x", $0) }.joined() + entry.name + "\0"
        return padded(Data(header.utf8)) + padded(entry.data)
    }

    private static func padded(_ data: Data) -> Data {
        data + Data(count: (alignment - data.count % alignment) % alignment)
    }
}
