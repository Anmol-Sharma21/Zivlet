import Darwin

/// The first form of an lz4 file, which `lz4 -l` still writes: blocks up to the end of the file and nothing else. One
/// that was cut between two blocks is as good as a whole one.
enum OldLZ4 {
    private static let magic: [UInt8] = [0x02, 0x21, 0x4C, 0x18]

    /// Only the first part of the file is looked at; nothing is known to write this form behind another.
    static func starts(_ file: Int32) -> Bool {
        var start = [UInt8](repeating: 0, count: magic.count)
        return pread(file, &start, start.count, 0) == start.count && start == magic
    }
}
