import Darwin
import ZivletCore
import ZivletEngineKit

/// Counts the records of a ZIP's directory, apart from libarchive. That keeps entries by where their files
/// start and drops every further one that starts at the same place, without a word.
struct ZipRecordCount {
    private enum Signature {
        static let record: UInt64 = 0x0201_4B50
        static let end: UInt64 = 0x0605_4B50
        static let zip64End: UInt64 = 0x0606_4B50
        static let zip64Locator: UInt64 = 0x0706_4B50
    }

    private static let endBytes = 22
    private static let locatorBytes = 20
    private static let zip64EndBytes = 56
    private static let recordBytes = 46
    /// The end of a ZIP may be followed by a comment of this length.
    private static let maxCommentBytes = 0xFFFF
    private static let windowBytes = 64 * 1024

    /// A 32-bit number that is in the record's ZIP64 part instead.
    private static let unset32: UInt64 = 0xFFFF_FFFF
    private static let zip64Part: UInt64 = 1

    /// What was found out about a whole directory.
    struct Found {
        /// The records that are there, or the number the end gives when that is larger.
        let count: Int
        let surroundings: ZipSurroundings
    }

    /// Where the directory ends, and what the end says about it.
    private struct Directory {
        let end: Int64
        let byteCount: UInt64
        let promised: UInt64
        /// Where it says it begins, which is less than where it does when something was put before the archive.
        let toldStart: UInt64
        /// Where the archive ends.
        let archiveEnd: Int64

        var start: Int64 { end - Int64(clamping: byteCount) }
    }

    private let file: Int32
    private let byteCount: Int64
    private let flag: CancellationFlag
    private var window: [UInt8] = []
    private var windowStart: Int64 = 0
    /// The smallest place that a record gives for its file.
    private var firstFile = UInt64.max

    /// Nil when there is no end to be found. Counting stops past the most entries an archive may have.
    static func find(_ file: Int32, byteCount: Int64, flag: CancellationFlag) throws(JobError) -> Found? {
        var counter = ZipRecordCount(file: file, byteCount: byteCount, flag: flag)
        guard let directory = try counter.directory() else { return nil }
        let found = try counter.walk(directory)
        // Nothing but an empty archive has no files before its directory.
        let fileBytes = Int64(clamping: directory.toldStart - min(counter.firstFile, directory.toldStart))
        let (start, overflow) = directory.start.subtractingReportingOverflow(fileBytes)
        return Found(
            // Both count more than an archive may hold as one too many.
            count: max(found, Int(min(directory.promised, UInt64(ArchiveLimits.maxHeaders + 1)))),
            surroundings: ZipSurroundings(start: overflow ? 0 : start, end: directory.archiveEnd))
    }

    private init(file: Int32, byteCount: Int64, flag: CancellationFlag) {
        self.file = file
        self.byteCount = byteCount
        self.flag = flag
    }

    /// The last end in the file counts, as for libarchive: a stored ZIP inside has one too.
    private mutating func directory() throws(JobError) -> Directory? {
        let first = max(0, byteCount - Int64(Self.endBytes + Self.maxCommentBytes))
        var place = byteCount - Int64(Self.endBytes)
        let tail = try bytes(at: first, count: Int(byteCount - first))
        while place >= first {
            let at = Int(place - first)
            if Self.number(tail[at..<at + 4]) == Signature.end {
                let end = place + Int64(Self.endBytes) + Int64(Self.number(tail[at + 20..<at + 22]))
                return try zip64Directory(before: place, archiveEnd: end)
                    ?? Directory(
                        end: place, byteCount: Self.number(tail[at + 12..<at + 16]),
                        promised: Self.number(tail[at + 10..<at + 12]),
                        toldStart: Self.number(tail[at + 16..<at + 20]), archiveEnd: end)
            }
            place -= 1
        }
        return nil
    }

    /// The ZIP64 end is where its locator says, or right before that when something was put in front of the archive.
    private mutating func zip64Directory(before end: Int64, archiveEnd: Int64) throws(JobError) -> Directory? {
        let locatorPlace = end - Int64(Self.locatorBytes)
        guard let locator = try field(at: locatorPlace, count: Self.locatorBytes),
            Self.number(locator[0..<4]) == Signature.zip64Locator
        else { return nil }
        let told = Int64(clamping: Self.number(locator[8..<16]))
        for place in [told, locatorPlace - Int64(Self.zip64EndBytes)] {
            guard let record = try field(at: place, count: Self.zip64EndBytes),
                Self.number(record[0..<4]) == Signature.zip64End
            else { continue }
            return Directory(
                end: place, byteCount: Self.number(record[40..<48]), promised: Self.number(record[32..<40]),
                toldStart: Self.number(record[48..<56]), archiveEnd: archiveEnd)
        }
        return nil
    }

    private mutating func walk(_ directory: Directory) throws(JobError) -> Int {
        var place = directory.start
        var count = 0
        while count <= ArchiveLimits.maxHeaders, place < directory.end,
            let record = try field(at: place, count: Self.recordBytes), Self.number(record[0..<4]) == Signature.record
        {
            count += 1
            firstFile = min(firstFile, try filePlace(record, at: place) ?? .max)
            let (name, extra, comment) = (record[28..<30], record[30..<32], record[32..<34])
            place += Int64(Self.recordBytes) + [name, extra, comment].reduce(0) { $0 + Int64(Self.number($1)) }
        }
        return count
    }

    /// Where a record says that its file is.
    private mutating func filePlace(_ record: [UInt8], at place: Int64) throws(JobError) -> UInt64? {
        let told = Self.number(record[42..<46])
        guard told == Self.unset32 else { return told }
        let (name, extra) = (Int64(Self.number(record[28..<30])), Int(Self.number(record[30..<32])))
        guard var rest = try field(at: place + Int64(Self.recordBytes) + name, count: extra)?[...] else { return nil }
        while rest.count >= 4 {
            let (kind, size) = (Self.number(rest.prefix(2)), Int(Self.number(rest.dropFirst(2).prefix(2))))
            let part = rest.dropFirst(4).prefix(size)
            // It has only the numbers that are unset in the record, and the two sizes come first.
            let before = [20..<24, 24..<28].count { Self.number(record[$0]) == Self.unset32 } * 8
            if kind == Self.zip64Part {
                return part.count >= before + 8 ? Self.number(part.dropFirst(before).prefix(8)) : nil
            }
            rest = rest.dropFirst(4 + size)
        }
        return nil
    }

    /// Nil when it does not fit into the file.
    private mutating func field(at place: Int64, count: Int) throws(JobError) -> [UInt8]? {
        guard place >= 0, place <= byteCount - Int64(count) else { return nil }
        if place < windowStart || place + Int64(count) > windowStart + Int64(window.count) {
            window = try bytes(at: place, count: Int(min(Int64(Self.windowBytes), byteCount - place)))
            windowStart = place
        }
        let at = Int(place - windowStart)
        return Array(window[at..<at + count])
    }

    private func bytes(at place: Int64, count: Int) throws(JobError) -> [UInt8] {
        if flag.isCancelled { throw .cancelled }
        var buffer = [UInt8](repeating: 0, count: count)
        var filled = 0
        while filled < count {
            let part = buffer.withUnsafeMutableBytes {
                pread(file, $0.baseAddress?.advanced(by: filled), count - filled, off_t(place) + off_t(filled))
            }
            if part < 0, errno == EINTR { continue }
            guard part > 0 else { throw .unsupportedInput(.unreadable) }
            filled += part
        }
        return buffer
    }

    private static func number(_ bytes: ArraySlice<UInt8>) -> UInt64 {
        bytes.reversed().reduce(0) { $0 << 8 | UInt64($1) }
    }
}
