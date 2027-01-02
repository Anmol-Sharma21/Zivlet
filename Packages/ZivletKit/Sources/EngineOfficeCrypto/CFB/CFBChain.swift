/// Follows the sector chains of a FAT or a mini FAT. The table comes from a file, so a walk never visits a sector
/// twice and never leaves the sectors that exist.
enum CFBChain {
    /// The sectors from `start` to the chain's end.
    static func whole(from start: UInt32, in table: [UInt32], sectors: Int) throws(CFBError) -> [UInt32] {
        try walk(from: start, in: table, sectors: sectors, needed: nil)
    }

    /// The first `count` sectors from `start`; a chain may be longer than its stream needs, but not shorter.
    static func first(
        _ count: Int, from start: UInt32, in table: [UInt32], sectors: Int
    ) throws(CFBError) -> [UInt32] {
        guard count <= sectors else { throw .chainTooShort }
        return try walk(from: start, in: table, sectors: sectors, needed: count)
    }

    private static func walk(
        from start: UInt32, in table: [UInt32], sectors: Int, needed: Int?
    ) throws(CFBError) -> [UInt32] {
        let reachable = min(sectors, table.count)
        var seen = [Bool](repeating: false, count: needed == 0 ? 0 : reachable)
        var chain: [UInt32] = []
        var next = start
        while chain.count != needed {
            guard next != CFBSector.endOfChain else {
                if needed == nil { break }
                throw .chainTooShort
            }
            let sector = Int(next)
            guard sector < reachable else { throw .sectorOutOfRange }
            guard !seen[sector] else { throw .chainLoop }
            seen[sector] = true
            chain.append(next)
            next = table[sector]
        }
        return chain
    }
}
