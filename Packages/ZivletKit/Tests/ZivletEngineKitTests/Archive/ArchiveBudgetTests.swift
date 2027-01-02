import Testing
import ZivletCore

@testable import ZivletEngineKit

extension ArchiveBudget {
    /// A block right after the one before it, as in any entry that is not sparse.
    fileprivate mutating func wrote(_ count: Int64, consumed: Int64) throws(JobError) {
        try willWrite(offset: entryExtent, count: count, consumed: consumed)
    }
}

@Suite("How much one archive may write")
struct ArchiveBudgetTests {
    private static let bomb = JobError.unsupportedInput(.archiveBomb)
    private static let gigabyte: Int64 = 1_000_000_000

    private func budget(archive: Int64 = gigabyte, free: Int64? = .max) -> ArchiveBudget {
        ArchiveBudget(archiveBytes: archive, freeBytes: free)
    }

    @Test func theEntryAfterTheHundredThousandthIsOneTooMany() throws {
        var budget = budget()
        for _ in 0..<100_000 { try budget.beginEntry(packedSize: 1) }
        #expect(throws: JobError.unsupportedInput(.tooManyEntries)) { try budget.beginEntry(packedSize: 1) }
        #expect(throws: JobError.unsupportedInput(.tooManyEntries)) { try budget.beginEntry(packedSize: 1) }
    }

    /// A Mac's metadata is no item, but even that is not endless, and its bytes count.
    @Test func metadataHasALimitOfItsOwn() throws {
        var budget = budget()
        for _ in 0..<200_000 { try budget.beginEntry(packedSize: 1, isMetadata: true) }
        for _ in 0..<100_000 { try budget.beginEntry(packedSize: 1) }
        #expect(throws: JobError.unsupportedInput(.tooManyEntries)) {
            try budget.beginEntry(packedSize: 1, isMetadata: true)
        }
        var bomb = self.budget(archive: 1_000)
        try bomb.beginEntry(packedSize: nil, isMetadata: true)
        #expect(throws: Self.bomb) { try bomb.willWrite(offset: 0, count: 2 * Self.gigabyte, consumed: 1_000) }
    }

    @Test func theTotalIsTwentyTimesTheArchiveAndAGigabyte() throws {
        var budget = budget(archive: 1_000)
        try budget.beginEntry(packedSize: 1_000)
        #expect(ArchiveLimits.maxExpandedBytes(archiveBytes: 1_000) == 1_000_020_000)
        for _ in 0..<10 {
            try budget.beginEntry(packedSize: 1_000)
            try budget.wrote(99_000_000, consumed: 0)
        }
        try budget.beginEntry(packedSize: 1_000)
        try budget.wrote(10_020_000, consumed: 0)
        #expect(throws: Self.bomb) { try budget.wrote(1, consumed: 0) }
        #expect(throws: Self.bomb) { try budget.wrote(0, consumed: 0) }
    }

    /// A tenth of the free space stays free, and never more than two gigabytes. Running into that is a full disk, not a
    /// suspicious archive.
    @Test(arguments: [
        (Int64(1_500_000_000), Int64(1_350_000_000)), (100_000, 90_000), (20_000_000_000, 18_000_000_000),
        (22_000_000_000, 20_000_000_000), (0, 0), (-1, 0), (.min, 0),
    ])
    func aShareOfTheDiskStaysFree(free: Int64, allowed: Int64) throws {
        var budget = budget(archive: 10 * Self.gigabyte, free: free)
        try budget.beginEntry(packedSize: nil)
        try budget.wrote(allowed, consumed: allowed)
        #expect(throws: JobError.diskFull) { try budget.wrote(1, consumed: 1) }
    }

    @Test func anEntryPastAHundredMegabytesMayNotBeAThousandTimesItsPackedSize() throws {
        var fine = budget()
        try fine.beginEntry(packedSize: 100_000)
        try fine.wrote(99_900_000, consumed: 0)  // 999 times
        try fine.wrote(100_000, consumed: 0)  // 1,000 times
        #expect(throws: Self.bomb) { try fine.wrote(1, consumed: 0) }

        var small = budget()
        try small.beginEntry(packedSize: 1)
        try small.wrote(99_999_999, consumed: 0)
        #expect(throws: Self.bomb) { try small.wrote(1, consumed: 0) }
    }

    /// A 200 MB entry of zeros stops long before it is all written.
    @Test func aRatioBombStopsAtAHundredMegabytes() throws {
        var budget = budget(archive: 200_000)
        try budget.beginEntry(packedSize: 200_000 / 2_000)
        var written: Int64 = 0
        #expect(throws: Self.bomb) {
            for _ in 0..<3_200 {
                try budget.wrote(65_536, consumed: 0)
                written += 65_536
            }
        }
        #expect(written < 100_100_000)
    }

    /// Solid and tar.* archives have no packed size per entry: the running total is held against the bytes read.
    @Test func aStreamIsJudgedByItsTotal() throws {
        var budget = budget()
        for _ in 0..<2 {
            try budget.beginEntry(packedSize: nil)
            try budget.wrote(50_000_000, consumed: 100_000)
        }
        try budget.beginEntry(packedSize: nil)
        #expect(throws: Self.bomb) { try budget.wrote(1, consumed: 100_000) }

        var growing = self.budget()
        try growing.beginEntry(packedSize: nil)
        try growing.wrote(150_000_000, consumed: 150_000)
    }

    /// A header may lie about its packed size; it is never believed past the archive's own size.
    @Test(arguments: [Int64.max, 1_000_000_000_000, 50_001])
    func aPackedSizeLargerThanTheArchiveIsNotBelieved(claimed: Int64) throws {
        var budget = budget(archive: 50_000)
        try budget.beginEntry(packedSize: claimed)
        #expect(throws: Self.bomb) { try budget.wrote(100_000_000, consumed: 0) }
    }

    /// A ZIP written as a stream says 0 in its header: that is "unknown", not a size, so the running total judges it.
    @Test(arguments: [Int64(0), -1, .min])
    func aPackedSizeOfNothingIsAnUnknownOne(claimed: Int64) throws {
        var fine = budget()
        try fine.beginEntry(packedSize: claimed)
        try fine.wrote(150_000_000, consumed: 150_000)
        var bomb = budget()
        try bomb.beginEntry(packedSize: claimed)
        #expect(throws: Self.bomb) { try bomb.wrote(150_000_001, consumed: 150_000) }
    }

    /// One byte at a huge offset makes a file of that size, and a volume without sparse files writes all of it.
    @Test func aSparseEntryIsChargedForWhatItWouldFill() throws {
        var total = budget(archive: 1_000)
        try total.beginEntry(packedSize: nil)
        #expect(throws: Self.bomb) { try total.willWrite(offset: 2_000_000_000, count: 1, consumed: 1_000) }

        var ratio = budget()
        try ratio.beginEntry(packedSize: nil)
        #expect(throws: Self.bomb) { try ratio.willWrite(offset: 100_000_000, count: 1, consumed: 1_000) }

        var disk = budget(free: 1_111)
        try disk.beginEntry(packedSize: nil)
        try disk.willWrite(offset: 999, count: 1, consumed: 1_000)
        #expect(throws: JobError.diskFull) { try disk.willWrite(offset: 1_000, count: 1, consumed: 1_000) }
    }

    /// A hole at the end is a block of no bytes at the file's size.
    @Test func aTrailingHoleIsCharged() throws {
        var budget = budget()
        try budget.beginEntry(packedSize: nil)
        #expect(throws: Self.bomb) { try budget.willWrite(offset: 200_000_000, count: 0, consumed: 1_000) }
    }

    @Test func bytesAreChargedOnceWhateverTheirOrder() throws {
        var budget = budget(free: 1_111)
        try budget.beginEntry(packedSize: nil)
        try budget.willWrite(offset: 500, count: 500, consumed: 1_000)
        try budget.willWrite(offset: 0, count: 500, consumed: 1_000)
        try budget.willWrite(offset: 0, count: 1_000, consumed: 1_000)
        try budget.beginEntry(packedSize: nil)
        #expect(throws: JobError.diskFull) { try budget.willWrite(offset: 0, count: 1, consumed: 1_000) }
    }

    @Test(arguments: [(Int64.max, Int64(1)), (.max, .max), (1, .max)])
    func anExtentPastTheLargestNumberIsABomb(offset: Int64, count: Int64) throws {
        var budget = budget()
        try budget.beginEntry(packedSize: nil)
        #expect(throws: Self.bomb) { try budget.willWrite(offset: offset, count: count, consumed: 1_000) }
    }

    @Test func aNegativeOffsetIsADamagedArchive() throws {
        var budget = budget()
        try budget.beginEntry(packedSize: nil)
        #expect(throws: JobError.unsupportedInput(.archiveDamaged)) {
            try budget.willWrite(offset: -1, count: 1, consumed: 1_000)
        }
    }

    /// The next entry must not start with a clean slate, whichever limit was passed.
    @Test func aSpentBudgetStaysSpent() throws {
        var ratio = budget()
        try ratio.beginEntry(packedSize: 1)
        #expect(throws: Self.bomb) { try ratio.wrote(100_000_000, consumed: 1_000_000_000) }
        #expect(throws: Self.bomb) { try ratio.beginEntry(packedSize: 1_000) }
        #expect(throws: Self.bomb) { try ratio.willWrite(offset: 0, count: 1, consumed: 1_000_000_000) }

        var disk = budget(free: 11)
        try disk.beginEntry(packedSize: nil)
        #expect(throws: JobError.diskFull) { try disk.wrote(11, consumed: 1_000) }
        #expect(throws: JobError.diskFull) { try disk.beginEntry(packedSize: nil) }

        var negative = budget()
        try negative.beginEntry(packedSize: nil)
        #expect(throws: JobError.self) { try negative.willWrite(offset: -1, count: 1, consumed: 1_000) }
        #expect(throws: JobError.unsupportedInput(.archiveDamaged)) { try negative.beginEntry(packedSize: nil) }
    }

    @Test func nothingOverflows() throws {
        #expect(ArchiveLimits.maxExpandedBytes(archiveBytes: .max) == .max)
        #expect(ArchiveLimits.maxExpandedBytes(archiveBytes: .max / 20) == .max)
        #expect(ArchiveLimits.maxExpandedBytes(archiveBytes: -5) == 1_000_000_000)
        var budget = budget(archive: .max)
        try budget.beginEntry(packedSize: .max)
        try budget.wrote(.max - 3_000_000_000, consumed: .max)
        #expect(throws: JobError.self) { try budget.wrote(.max, consumed: .max) }
        #expect(throws: JobError.self) { try budget.wrote(.max, consumed: .max) }
    }

    /// An error code passed on as a count must not give room back.
    @Test func aNegativeCountIsRefused() throws {
        var budget = budget()
        try budget.beginEntry(packedSize: 1)
        #expect(throws: JobError.self) { try budget.wrote(-30, consumed: 0) }
    }
}
