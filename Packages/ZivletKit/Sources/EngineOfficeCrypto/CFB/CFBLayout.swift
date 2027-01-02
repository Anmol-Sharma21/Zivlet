/// Where every part of a container goes, in sectors after the header: the large stream first, so it can be
/// written while it is made, then the mini stream, the mini FAT, the directory, the FAT and the DIFAT.
struct CFBLayout: Equatable, Sendable {
    let version: CFBVersion
    let large: Range<Int>
    let miniStream: Range<Int>
    let miniFAT: Range<Int>
    let directory: Range<Int>
    let fat: Range<Int>
    let difat: Range<Int>
    /// The first mini sector of each small stream; nil for an empty one.
    let miniStarts: [Int?]
    let miniSectors: Int

    var sectors: Int { difat.upperBound }
    var fileBytes: Int { (1 + sectors) * version.sectorBytes }

    /// `largeStream` is the size of the one stream with sectors of its own (4,096 bytes at least); `smallStreams` are
    /// the sizes of those in the mini stream; `entries` counts the directory's entries with the root.
    static func plan(
        largeStream: Int?, smallStreams: [Int], entries: Int, version: CFBVersion
    ) throws(CFBError) -> CFBLayout {
        guard smallStreams.allSatisfy({ $0 < CFBSector.miniStreamCutoff }) else { throw .streamTooLarge }
        guard largeStream.map({ $0 >= CFBSector.miniStreamCutoff }) ?? true else { throw .unwritable }
        guard entries <= OfficeLimits.directoryEntries else { throw .tooManyEntries }

        let sectorBytes = version.sectorBytes
        let mini = miniPlaces(smallStreams)
        let large = 0..<(largeStream ?? 0).blocks(of: sectorBytes)
        let miniStream = large.following((mini.total * CFBSector.miniBytes).blocks(of: sectorBytes))
        let miniFAT = miniStream.following((mini.total * 4).blocks(of: sectorBytes))
        let directory = miniFAT.following((entries * CFBDirectoryEntry.byteCount).blocks(of: sectorBytes))
        let tables = tableSectors(after: directory.upperBound, version: version)
        let fat = directory.following(tables.fat)
        return CFBLayout(
            version: version, large: large, miniStream: miniStream, miniFAT: miniFAT, directory: directory, fat: fat,
            difat: fat.following(tables.difat), miniStarts: mini.starts, miniSectors: mini.total)
    }

    private static func miniPlaces(_ sizes: [Int]) -> (starts: [Int?], total: Int) {
        var total = 0
        let starts = sizes.map { size -> Int? in
            defer { total += size.blocks(of: CFBSector.miniBytes) }
            return size == 0 ? nil : total
        }
        return (starts, total)
    }

    /// The FAT has an entry for every sector, its own and the DIFAT's included, so both counts are found together:
    /// each round can only grow them, and it ends when a round changes nothing.
    private static func tableSectors(after fixed: Int, version: CFBVersion) -> (fat: Int, difat: Int) {
        let perSector = version.sectorBytes / 4
        var (fat, difat) = (0, 0)
        while true {
            let neededFAT = (fixed + fat + difat).blocks(of: perSector)
            // A DIFAT sector's last word links to the next one.
            let neededDIFAT = max(0, neededFAT - CFBHeader.fatLocationCount).blocks(of: perSector - 1)
            if neededFAT == fat, neededDIFAT == difat { return (fat, difat) }
            (fat, difat) = (neededFAT, neededDIFAT)
        }
    }
}

extension Range<Int> {
    /// The `count` sectors after this range.
    fileprivate func following(_ count: Int) -> Range<Int> { upperBound..<(upperBound + count) }
}
