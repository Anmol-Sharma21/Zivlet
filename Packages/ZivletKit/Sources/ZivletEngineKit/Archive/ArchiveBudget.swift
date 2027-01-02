import ZivletCore

/// What one archive may still write, counted in bytes that were really written: sizes in headers are
/// claims. A budget that has run out stays so.
public struct ArchiveBudget: Sendable {
    private let archiveBytes: Int64
    private let expansionLimit: Int64
    private let diskLimit: Int64
    private var entries = 0
    /// The same with a Mac's metadata, which is left out.
    private var headers = 0
    private var written: Int64 = 0
    /// How far the current entry reaches: the file it would make, holes included.
    private(set) var entryExtent: Int64 = 0
    /// Nil while the current entry has no packed size of its own.
    private var packedBytes: Int64?
    /// Why the budget ran out. The next entry does not start afresh.
    private var spent: JobError?

    /// `archiveBytes` is the archive's size (all volumes of a set), `freeBytes` what the output's disk has left:
    /// for files that go there as they are unpacked. It is nil when they go into another archive, whose writer watches
    /// its own size.
    public init(archiveBytes: Int64, freeBytes: Int64?) {
        self.archiveBytes = max(0, archiveBytes)
        expansionLimit = ArchiveLimits.maxExpandedBytes(archiveBytes: archiveBytes)
        diskLimit = freeBytes.map(ArchiveLimits.maxDiskBytes) ?? .max
    }

    /// Call for every header, also of an entry that is left out. `packedSize` is nil when the archive does not say, and
    /// for a hardlink that becomes a copy; zero or less, which a ZIP written as a stream has there, is no size either.
    /// `isMetadata` is for the files macOS puts beside others (`ArchiveEntry.isMacMetadata`); their bytes count as any.
    public mutating func beginEntry(packedSize: Int64?, isMetadata: Bool = false) throws(JobError) {
        try checkNotSpent()
        guard headers < ArchiveLimits.maxHeaders, isMetadata || entries < ArchiveLimits.maxEntries else {
            throw spend(.unsupportedInput(.tooManyEntries))
        }
        headers += 1
        if !isMetadata { entries += 1 }
        entryExtent = 0
        // No entry is packed into more bytes than the archive has.
        packedBytes = packedSize.flatMap { $0 > 0 ? min($0, archiveBytes) : nil }
    }

    /// Call before writing a block of `count` bytes at `offset`, and once with no bytes at the entry's size when it ends
    /// in a hole. What counts is how far the entry reaches, not the bytes in the block: one byte at a huge offset makes
    /// a huge file, and a volume without sparse files writes all of it. `consumed` is how much of the archive has been
    /// read so far.
    public mutating func willWrite(offset: Int64, count: Int64, consumed: Int64) throws(JobError) {
        try checkNotSpent()
        guard offset >= 0 else { throw spend(.unsupportedInput(.archiveDamaged)) }
        guard count >= 0 else { throw spend(.internalInvariant("A negative byte count from an archive.")) }
        let extent = max(entryExtent, Self.sum(offset, count))
        written = Self.sum(written, extent - entryExtent)
        entryExtent = extent
        guard written <= expansionLimit else { throw spend(.unsupportedInput(.archiveBomb)) }
        guard written <= diskLimit else { throw spend(.diskFull) }
        let isBomb =
            packedBytes.map { Self.isBomb(written: entryExtent, packed: $0) }
            ?? Self.isBomb(written: written, packed: max(0, consumed))
        guard !isBomb else { throw spend(.unsupportedInput(.archiveBomb)) }
    }

    private func checkNotSpent() throws(JobError) {
        if let spent { throw spent }
    }

    private mutating func spend(_ error: JobError) -> JobError {
        spent = error
        return error
    }

    private static func isBomb(written: Int64, packed: Int64) -> Bool {
        guard written >= ArchiveLimits.ratioFloor else { return false }
        let (allowed, overflow) = packed.multipliedReportingOverflow(by: ArchiveLimits.maxRatio)
        return !overflow && written > allowed
    }

    private static func sum(_ total: Int64, _ count: Int64) -> Int64 {
        let (sum, overflow) = total.addingReportingOverflow(count)
        return overflow ? .max : sum
    }
}
