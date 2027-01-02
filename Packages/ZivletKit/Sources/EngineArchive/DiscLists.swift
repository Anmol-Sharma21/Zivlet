import Darwin
import ZivletCore
import ZivletEngineKit

/// What a disc image holds besides the one list of files that libarchive reads (ISO 9660, with its extensions): the same
/// or more files in UDF (ECMA-167) or in a Mac's HFS, and the lists of later sessions. Many discs have every file in
/// both. Each of those systems writes down how many it has, so only more than were found is a reason to speak up.
enum DiscLists {
    private static let sectorBytes: Int64 = 2_048

    /// `itemCount` is how many files and links libarchive found.
    static func flaw(_ file: Int32, itemCount: Int, _ flag: CancellationFlag) throws(JobError) -> SkippedItems.Reason? {
        let counts = [udfCount(file), macCount(file)].compactMap { $0 }
        if counts.contains(where: { $0.isMore(than: itemCount) }) { return .otherFileList }
        return try hasLaterSession(file, flag) ? .trailingData : nil
    }

    /// How many files another list has.
    private enum Count {
        case known(UInt64)
        case unknown

        /// Nobody filled in a count of zero when there are files.
        func isMore(than found: Int) -> Bool {
            switch self {
            case .unknown: true
            case .known(let count): count > UInt64(found) || (count == 0 && found > 0)
            }
        }
    }

    private static func sector(_ file: Int32, _ index: UInt64) -> [UInt8] {
        guard index <= UInt64(Int64.max / sectorBytes) else { return [] }
        let bytes = RarBlocks.bytes(file, Int64(index) * sectorBytes, Int(sectorBytes))
        return bytes.count == Int(sectorBytes) ? bytes : []
    }

    private static func number(_ bytes: [UInt8], _ place: Int, _ count: Int = 4) -> UInt64? {
        bytes.count >= place + count ? RarBlocks.number(bytes[place..<place + count]) : nil
    }
}

// MARK: - UDF

extension DiscLists {
    private static let firstVolumeSector: UInt64 = 16
    private static let volumeMarks = ["CD001", "BEA01", "BOOT2", "CDW02", "TEA01"].map { Array($0.utf8) }
    private static let udfMarks = ["NSR02", "NSR03"].map { Array($0.utf8) }
    /// More descriptors than any disc has.
    private static let maxDescriptors: UInt64 = 64
    private static let anchorSector: UInt64 = 256

    private enum Tag { static let anchor: UInt64 = 2, volume: UInt64 = 6, end: UInt64 = 8, integrity: UInt64 = 9 }

    /// Nil when the disc has no UDF.
    private static func udfCount(_ file: Int32) -> Count? {
        for index in firstVolumeSector..<firstVolumeSector + maxDescriptors {
            let mark = Array(sector(file, index).dropFirst().prefix(5))
            if udfMarks.contains(mark) { return countedByUDF(file).map { .known($0) } ?? .unknown }
            guard volumeMarks.contains(mark) else { return nil }
        }
        return nil
    }

    /// The anchor leads to the volume's descriptors, one of these to its integrity record, and that has the count.
    private static func countedByUDF(_ file: Int32) -> UInt64? {
        let anchor = sector(file, anchorSector)
        guard number(anchor, 0, 2) == Tag.anchor,
            let volume = descriptors(file, anchor, extentAt: 16).last(where: { number($0, 0, 2) == Tag.volume }),
            let record = descriptors(file, volume, extentAt: 432).last(where: { number($0, 0, 2) == Tag.integrity }),
            let partitions = number(record, 72), partitions <= maxDescriptors
        else { return nil }
        // Two numbers for each partition, and the name of the program that wrote the record.
        return number(record, 80 + 8 * Int(partitions) + 32)
    }

    /// The sectors of the extent, a length and a first sector, that a descriptor has at `place`.
    private static func descriptors(_ file: Int32, _ descriptor: [UInt8], extentAt place: Int) -> [[UInt8]] {
        guard let byteCount = number(descriptor, place), let first = number(descriptor, place + 4) else { return [] }
        let count = min(byteCount / UInt64(sectorBytes), maxDescriptors)
        let all = (first..<first + count).map { sector(file, $0) }
        return Array(all.prefix { number($0, 0, 2) != Tag.end })
    }
}

// MARK: - HFS and HFS Plus

extension DiscLists {
    private static let mapMark = Array("PM".utf8)
    private static let macPartition = Array("Apple_HFS".utf8)
    private static let mapUnits: [Int64] = [512, 2_048]
    private static let maxPartitions: Int64 = 64
    private static let volumeHeaderAt: Int64 = 1_024
    private static let plusMarks = ["H+", "HX"].map { Array($0.utf8) }
    private static let oldMark = Array("BD".utf8)

    /// Nil when the disc has no such volume, alone or in a partition.
    private static func macCount(_ file: Int32) -> Count? {
        let counts = ([0] + partitions(file)).compactMap { start in macCount(file, at: start + volumeHeaderAt) }
        return counts.first { if case .unknown = $0 { true } else { false } }
            ?? counts.max { first, second in
                guard case .known(let one) = first, case .known(let other) = second else { return false }
                return one < other
            }
    }

    private static func partitions(_ file: Int32) -> [Int64] {
        mapUnits.flatMap { unit in
            (1...maxPartitions).lazy.map { RarBlocks.bytes(file, $0 * unit, 64) }
                .prefix { $0.starts(with: mapMark) && $0.count == 64 }
                .filter { $0[48...].starts(with: macPartition) }
                .map { Int64(bigEndian($0[8..<12])) * unit }
        }
    }

    private static func macCount(_ file: Int32, at place: Int64) -> Count? {
        let header = RarBlocks.bytes(file, place, 128)
        guard header.count == 128 else { return nil }
        let mark = Array(header.prefix(2))
        if plusMarks.contains(mark) { return .known(bigEndian(header[32..<36])) }
        guard mark == oldMark else { return nil }
        // An old volume may only be the wrapping of a new one.
        return plusMarks.contains(Array(header[124..<126])) ? .unknown : .known(bigEndian(header[84..<88]))
    }

    private static func bigEndian(_ bytes: ArraySlice<UInt8>) -> UInt64 { bytes.reduce(0) { $0 << 8 | UInt64($1) } }
}

// MARK: - Sessions

extension DiscLists {
    private static let sessionMark: [UInt8] = [1] + Array("CD001".utf8) + [1]
    private static let volumeSizeAt = 80
    private static let chunkSectors: Int64 = 512

    /// A disc that was written in several goes has a whole list for each, behind the ones before; libarchive reads the
    /// first.
    private static func hasLaterSession(_ file: Int32, _ flag: CancellationFlag) throws(JobError) -> Bool {
        let first = sector(file, firstVolumeSector)
        guard first.starts(with: sessionMark), let size = number(first, volumeSizeAt), size > firstVolumeSector else {
            return false
        }
        var place = Int64(size) * sectorBytes
        while true {
            if flag.isCancelled { throw .cancelled }
            let data = lseek(file, off_t(place), SEEK_DATA)
            if data < 0, errno == ENXIO { return false }
            // Not every file system knows its holes; then everything is read.
            place = max(place, Int64(data) / sectorBytes * sectorBytes)
            let bytes = RarBlocks.bytes(file, place, Int(chunkSectors * sectorBytes))
            guard !bytes.isEmpty else { return false }
            for start in stride(from: 0, to: bytes.count, by: Int(sectorBytes))
            where bytes[start...].starts(with: sessionMark) { return true }
            place += chunkSectors * sectorBytes
        }
    }
}
