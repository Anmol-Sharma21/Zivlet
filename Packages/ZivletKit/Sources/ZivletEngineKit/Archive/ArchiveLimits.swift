import Darwin

/// The limits on an archive Zivlet opens. Past one of them the job stops; there is no
/// "Continue".
public enum ArchiveLimits {
    /// Entries in one archive, and items it may create, implied folders included.
    public static let maxEntries = 100_000
    /// Entries with a Mac's metadata aside, which are not written: as Finder packs them there is a `._` file for each
    /// item, and a folder in `__MACOSX` for each folder.
    public static let maxHeaders = 3 * maxEntries
    /// An archive may write this many times its own size…
    static let expansionFactor: Int64 = 20
    /// …and this much more, so that a small archive of plain text is no bomb.
    static let expansionAllowance: Int64 = 1_000_000_000
    /// Extraction leaves this share of the free space alone, so that a small job fits on a nearly full disk…
    static let freeSpaceShare: Int64 = 10
    /// …and never has to leave more than this.
    static let maxFreeSpaceReserve: Int64 = 2_000_000_000
    /// The ratio is judged from here on.
    static let ratioFloor: Int64 = 100_000_000
    static let maxRatio: Int64 = 1_000
    /// Names in one path. Real archives stay far below it, and every entry costs its depth.
    public static let maxDepth = 128
    /// One name, in UTF-8 bytes.
    static let maxNameBytes = 255
    /// A whole path, the folder's own included: `PATH_MAX` counts the closing NUL.
    static let maxPathBytes = Int(PATH_MAX) - 1

    /// What an archive of this size may write. Saturates instead of overflowing.
    static func maxExpandedBytes(archiveBytes: Int64) -> Int64 {
        let (product, tooLarge) = max(0, archiveBytes).multipliedReportingOverflow(by: expansionFactor)
        let (sum, overflow) = product.addingReportingOverflow(expansionAllowance)
        return tooLarge || overflow ? .max : sum
    }

    /// What the disk has room for.
    static func maxDiskBytes(freeBytes: Int64) -> Int64 {
        let free = max(0, freeBytes)
        return free - min(free / freeSpaceShare, maxFreeSpaceReserve)
    }
}
