import Foundation

/// Reads a compound file ([MS-CFB]), version 3 or 4. The file is not trusted: every count,
/// sector, chain, name and link is checked before it is used, and the tables kept on the heap are bounded by what the
/// file's size can need. Opening checks the tables and the whole directory; a stream's own chain is checked when the
/// stream is asked for.
struct CFBReader: Sendable {
    let version: CFBVersion
    private let sectors: CFBSectors
    private let fat: [UInt32]
    private let miniFAT: [UInt32]
    /// The sectors of the mini stream, in order.
    private let miniStream: [UInt32]
    private let miniSectors: Int
    private let entries: [CFBDirectoryEntry]
    /// The children of the root and of every storage, by the parent's place.
    private let children: [Int: [Int]]

    init(mapping file: PrivateFile) throws(CFBError) {
        try self.init(FileBytes(try file.mapped(limit: OfficeLimits.containerBytes)))
    }

    init(_ file: FileBytes) throws(CFBError) {
        guard file.count <= OfficeLimits.containerBytes else { throw .tooLarge }
        let start = try file.bytes(at: 0, count: min(file.count, CFBHeader.byteCount))
        let header = try CFBHeader.parse(start, fileBytes: file.count)
        version = header.version
        sectors = CFBSectors(file: file, version: header.version)
        fat = try Self.fat(header, sectors)

        let directory = try CFBChain.whole(from: header.firstDirectorySector, in: fat, sectors: sectors.count)
        entries = try Self.entries(directory, sectors)
        children = try Self.children(entries)

        let root = entries[0]
        let miniBytes = try sectors.checked(size: root.size)
        miniStream = try CFBChain.first(
            miniBytes.blocks(of: sectors.size), from: root.start, in: fat, sectors: sectors.count)
        miniSectors = miniBytes / CFBSector.miniBytes
        miniFAT = try Self.miniFAT(header, sectors, fat: fat, entries: miniSectors)
    }

    /// The entry at a path below the root; names match whatever their case.
    func entry(at path: [String]) -> CFBDirectoryEntry? {
        var place = 0
        for name in path {
            guard let name = try? CFBName(name),
                let next = children[place]?.first(where: { entries[$0].name?.matches(name) == true })
            else { return nil }
            place = next
        }
        return place == 0 ? nil : entries[place]
    }

    /// All bytes of a stream of at most `OfficeLimits.descriptorBytes`.
    func smallStream(at path: [String]) throws(CFBError) -> [UInt8] {
        guard let entry = entry(at: path), entry.kind == .stream else { throw .noSuchStream }
        guard entry.size <= UInt64(OfficeLimits.descriptorBytes) else { throw .streamTooLarge }
        var cursor = try cursor(entry)
        let bytes = [UInt8](unsafeUninitializedCapacity: cursor.length) { buffer, count in
            count = cursor.read(into: UnsafeMutableRawBufferPointer(buffer))
        }
        guard bytes.count == cursor.length else { throw .truncated }
        return bytes
    }

    /// A stream of any size, to be read in pieces.
    func largeStream(at path: [String]) throws(CFBError) -> CFBStreamCursor {
        guard let entry = entry(at: path), entry.kind == .stream else { throw .noSuchStream }
        return try cursor(entry)
    }

    private func cursor(_ entry: CFBDirectoryEntry) throws(CFBError) -> CFBStreamCursor {
        let length = try sectors.checked(size: entry.size)
        guard length >= CFBSector.miniStreamCutoff else {
            let chain = try CFBChain.first(
                length.blocks(of: CFBSector.miniBytes), from: entry.start, in: miniFAT, sectors: miniSectors)
            return CFBStreamCursor(
                file: sectors.file, places: chain.map(miniPlace), placeBytes: CFBSector.miniBytes, length: length)
        }
        let chain = try CFBChain.first(
            length.blocks(of: sectors.size), from: entry.start, in: fat, sectors: sectors.count)
        return CFBStreamCursor(
            file: sectors.file, places: chain.map(sectors.place), placeBytes: sectors.size, length: length)
    }

    /// Where a mini sector lies in the file. `miniSectors` bounds the chain, so the mini stream has its sector.
    private func miniPlace(_ mini: UInt32) -> Int {
        let offset = Int(mini) * CFBSector.miniBytes
        return sectors.place(miniStream[offset / sectors.size]) + offset % sectors.size
    }
}

// MARK: - Opening

extension CFBReader {
    /// The FAT, no longer than the file has sectors.
    private static func fat(_ header: CFBHeader, _ sectors: CFBSectors) throws(CFBError) -> [UInt32] {
        let needed = sectors.count.blocks(of: sectors.words)
        return try table(from: fatLocations(header, sectors).prefix(needed), sectors)
    }

    /// The FAT sectors' places: the header's, then those of the DIFAT sectors. Entries past the header's count are
    /// not read, so a stray DIFAT start in a file that needs none does no harm.
    private static func fatLocations(_ header: CFBHeader, _ sectors: CFBSectors) throws(CFBError) -> [UInt32] {
        let count = Int(header.fatSectors)
        var locations = Array(header.fatLocations.prefix(count))
        var next = header.firstDIFATSector
        var seen = Set<UInt32>()
        while locations.count < count {
            guard next != CFBSector.endOfChain, seen.count < Int(header.difatSectors) || seen.contains(next) else {
                throw .chainTooShort
            }
            guard seen.insert(next).inserted else { throw .chainLoop }
            let words = try sectors.words(in: next)
            locations += words.dropLast().prefix(count - locations.count)
            next = words[words.count - 1]
        }
        return locations
    }

    /// The mini FAT, no longer than the mini stream has mini sectors.
    private static func miniFAT(
        _ header: CFBHeader, _ sectors: CFBSectors, fat: [UInt32], entries: Int
    ) throws(CFBError) -> [UInt32] {
        guard header.miniFATSectors > 0 else { return [] }
        let chain = try CFBChain.whole(from: header.firstMiniFATSector, in: fat, sectors: sectors.count)
        return try table(from: chain.prefix(entries.blocks(of: sectors.words)), sectors)
    }

    private static func table(from places: ArraySlice<UInt32>, _ sectors: CFBSectors) throws(CFBError) -> [UInt32] {
        var table: [UInt32] = []
        table.reserveCapacity(places.count * sectors.words)
        for place in places { table += try sectors.words(in: place) }
        return table
    }

    private static func entries(_ chain: [UInt32], _ sectors: CFBSectors) throws(CFBError) -> [CFBDirectoryEntry] {
        let perSector = sectors.size / CFBDirectoryEntry.byteCount
        guard chain.count * perSector <= OfficeLimits.directoryEntries else { throw .tooManyEntries }
        var entries: [CFBDirectoryEntry] = []
        for sector in chain {
            let bytes = try sectors.bytes(in: sector)
            for start in stride(from: 0, to: bytes.count, by: CFBDirectoryEntry.byteCount) {
                let raw = Array(bytes[start..<(start + CFBDirectoryEntry.byteCount)])
                entries.append(try .parse(raw, version: sectors.version))
            }
        }
        guard entries.first?.kind == .root else { throw .directoryKind }
        return entries
    }

    /// Walks the whole directory from the root, so a link that loops through several storages is found too.
    private static func children(_ entries: [CFBDirectoryEntry]) throws(CFBError) -> [Int: [Int]] {
        var children: [Int: [Int]] = [:]
        var seen: Set<Int> = [0]
        var waiting = [0]
        while let parent = waiting.popLast() {
            let found = try CFBSiblingTree.children(of: parent, in: entries)
            for child in found {
                guard seen.insert(child).inserted else { throw .directoryLinks }
            }
            children[parent] = found
            waiting += found.filter { entries[$0].kind == .storage }
        }
        return children
    }
}

/// The sectors of a container; only whole ones count.
struct CFBSectors: Sendable {
    let file: FileBytes
    let version: CFBVersion
    let count: Int

    init(file: FileBytes, version: CFBVersion) {
        self.file = file
        self.version = version
        count = CFBHeader.sectorCount(fileBytes: file.count, version: version)
    }

    var size: Int { version.sectorBytes }
    /// How many 32-bit entries a sector of a table has.
    var words: Int { size / 4 }

    /// Where a sector starts in the file.
    func place(_ sector: UInt32) -> Int { (Int(sector) + 1) * size }

    func bytes(in sector: UInt32) throws(CFBError) -> [UInt8] {
        guard Int(sector) < count else { throw .sectorOutOfRange }
        return try file.bytes(at: place(sector), count: size)
    }

    func words(in sector: UInt32) throws(CFBError) -> [UInt32] {
        try bytes(in: sector).withUnsafeBytes { raw in
            (0..<words).map { UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self)) }
        }
    }

    /// A stream's size as an `Int`, if the file could hold it at all.
    func checked(size: UInt64) throws(CFBError) -> Int {
        guard size <= UInt64(file.count) else { throw .chainTooShort }
        return Int(size)
    }
}
