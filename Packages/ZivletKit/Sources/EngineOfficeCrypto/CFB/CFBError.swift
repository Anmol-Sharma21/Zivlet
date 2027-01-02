import Foundation

/// Why a compound file was refused, or could not be written. No case carries a name or a byte of the file.
enum CFBError: Error, Equatable, Sendable {
    /// The first eight bytes are not a compound file's.
    case notCompoundFile
    case version, byteOrder, sectorSize, miniSectorSize, miniStreamCutoff
    /// A count in the header names more sectors than the file holds.
    case sectorCount
    /// The file ends before something it must hold.
    case truncated
    /// A chain or a start names a sector the file, or its table, does not have.
    case sectorOutOfRange
    case chainLoop
    /// A chain ends before the size its stream gives.
    case chainTooShort
    /// A directory entry of a kind that may not be there.
    case directoryKind
    /// A name that is empty, too long, badly measured or has a forbidden character.
    case name
    /// A sibling or child link that leaves the table, loops, or leads to the root or an unused entry.
    case directoryLinks
    case tooManyEntries
    /// No stream at the path asked for.
    case noSuchStream
    /// A stream too large to be read whole, or to be written as a small one.
    case streamTooLarge
    /// The file is over `OfficeLimits.containerBytes`.
    case tooLarge
    case unreadable, unwritable
    /// The volume is full, or its quota is used up.
    case noSpace
    case cancelled

    /// Why a file could not be written, by `errno`.
    static func writing(_ code: Int32) -> CFBError { code == ENOSPC || code == EDQUOT ? .noSpace : .unwritable }
}
