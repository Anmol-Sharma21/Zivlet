import CArchive
import Darwin
import ZivletCore
import ZivletEngineKit

/// Whether an archive that was read to its end has the mark that says so, and whether anything follows it.
/// TAR, RAR and LHA archives are read from front to back, so one that was cut off between two files looks whole, and
/// libarchive calls it that. Some tools never wrote the mark, so its absence is told and not refused. Every other kind
/// counts or lists its files. What follows the end may be a second archive, which libarchive never looks for.
enum ArchiveEndMark {
    private static let rar4End: UInt64 = 0x7B
    private static let rar5End: UInt64 = 5
    /// Blocks that may stand between the last file and the end: comments, recovery records.
    private static let maxBlocks = 1_000

    private static let cabinetMark = Array("MSCF".utf8)
    private static let cabinetSizeAt = 8..<12
    private static let sevenZipMark: [UInt8] = [0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C]
    /// Where a 7z says how far behind its first bytes its directory is, and how long that is.
    private static let directoryPlaceAt = 12..<20
    private static let directorySizeAt = 20..<28
    private static let sevenZipStartBytes = 32

    private enum End {
        case missing
        /// Zeros may fill up the rest of the file.
        case at(Int64)
        /// The kind has no end that could be looked behind.
        case unknown
    }

    /// What is wrong with the end, if anything. Ask only after libarchive has said that there are no more entries. `file`
    /// is the archive as it is on disk, and `unpacked`, read to its end, what its compression holds. `itemCount` is how
    /// many entries that are no folders were found.
    static func flaw(
        _ archive: OpaquePointer, _ file: Int32, _ unpacked: UnpackedSource?, itemCount: Int, _ flag: CancellationFlag
    ) throws(JobError) -> SkippedItems.Reason? {
        switch archive_format(archive) & ARCHIVE_FORMAT_BASE_MASK {
        case ARCHIVE_FORMAT_ISO9660: return try DiscLists.flaw(file, itemCount: itemCount, flag)
        case ARCHIVE_FORMAT_CAB: return isFollowedByCabinet(file) ? .trailingData : nil
        default: break
        }
        switch end(archive, file) {
        case .missing: return .missingEnd
        case .unknown: return nil
        case .at(let end):
            if let unpacked { return unpacked.contentEnd > end ? .trailingData : nil }
            return try ZeroBytes.areFollowed(in: file, from: end, flag) ? .trailingData : nil
        }
    }

    private static func end(_ archive: OpaquePointer, _ file: Int32) -> End {
        // Where libarchive looked for another header and found none, and what it used up.
        let (place, used) = (archive_read_header_position(archive), archive_filter_bytes(archive, 0))
        switch archive_format(archive) & ARCHIVE_FORMAT_BASE_MASK {
        // The blocks of zeros at the end are used up when they are there, and nothing is when they are not.
        case ARCHIVE_FORMAT_TAR: return used <= place ? .missing : .at(used)
        // libarchive refuses one without its last entry.
        case ARCHIVE_FORMAT_CPIO: return .at(used)
        case ARCHIVE_FORMAT_LHA: return RarBlocks.bytes(file, place, 1) == [0] ? .at(place + 1) : .missing
        case ARCHIVE_FORMAT_RAR: return end(.four, file, from: place)
        case ARCHIVE_FORMAT_RAR_V5: return end(.five, file, from: place)
        case ARCHIVE_FORMAT_7ZIP: return sevenZipEnd(file)
        default: return .unknown
        }
    }

    private static func end(_ version: RarBlocks.Version, _ file: Int32, from start: Int64) -> End {
        var place = start
        for _ in 0..<maxBlocks {
            guard let block = RarBlocks.block(version, file, at: place) else { return .missing }
            if block.kind == (version == .four ? rar4End : rar5End) { return .at(block.next) }
            guard block.next > place else { return .missing }
            place = block.next
        }
        return .missing
    }

    /// libarchive has found the directory there, so it is in the file.
    private static func sevenZipEnd(_ file: Int32) -> End {
        let start = RarBlocks.bytes(file, 0, sevenZipStartBytes)
        guard start.count == sevenZipStartBytes, start.starts(with: sevenZipMark) else { return .unknown }
        let parts = [directoryPlaceAt, directorySizeAt].map { Int64(clamping: RarBlocks.number(start[$0])) }
        let (end, overflow) = parts[0].addingReportingOverflow(parts[1])
        guard !overflow, end < .max - Int64(sevenZipStartBytes) else { return .unknown }
        return .at(Int64(sevenZipStartBytes) + end)
    }

    /// Only another cabinet counts: a signature may follow one, and holds no files.
    private static func isFollowedByCabinet(_ file: Int32) -> Bool {
        let start = RarBlocks.bytes(file, 0, cabinetSizeAt.upperBound)
        guard start.count == cabinetSizeAt.upperBound, start.starts(with: cabinetMark) else { return false }
        return RarBlocks.bytes(file, Int64(RarBlocks.number(start[cabinetSizeAt])), cabinetMark.count) == cabinetMark
    }
}
