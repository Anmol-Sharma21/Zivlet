import Foundation

/// Takes a stream's bytes in order, a piece at a time.
protocol LargeStreamSink: AnyObject {
    func write(_ bytes: UnsafeRawBufferPointer) throws(OfficeCryptoError)
}

/// Where a container's bytes go.
protocol CFBOutput: AnyObject {
    func write(_ bytes: UnsafeRawBufferPointer, at offset: Int) throws(CFBError)
}

/// Writes at given places of an open file. The caller opens and closes it.
final class FileOutput: CFBOutput {
    private let handle: FileHandle

    init(_ handle: FileHandle) { self.handle = handle }

    func write(_ bytes: UnsafeRawBufferPointer, at offset: Int) throws(CFBError) {
        var done = 0
        while done < bytes.count {
            let rest = UnsafeRawBufferPointer(rebasing: bytes[done...])
            let written = pwrite(handle.fileDescriptor, rest.baseAddress, rest.count, off_t(offset + done))
            if written < 0, errno == EINTR { continue }
            guard written > 0 else { throw .writing(errno) }
            done += written
        }
    }
}

/// Writes a compound file ([MS-CFB]) in one pass. The writer is the sink of its one large stream, whose
/// bytes go out as they come; `finish` adds the other streams and the tables after it and the header last, so a file
/// cut short has no header and opens as nothing. A large stream that ends below 4,096 bytes goes into the mini
/// stream, as the format wants.
final class CFBWriter: LargeStreamSink {
    /// The most one `write` takes.
    static let largestWrite = 4_096

    private let output: any CFBOutput
    private let version: CFBVersion
    /// The large stream's first bytes, until there are enough of them to have sectors of their own.
    private var held: [UInt8] = []
    /// How many of the large stream's bytes are in the file.
    private var written = 0

    init(output: any CFBOutput, version: CFBVersion) {
        self.output = output
        self.version = version
    }

    func write(_ bytes: UnsafeRawBufferPointer) throws(OfficeCryptoError) {
        do { try add(bytes) } catch { throw .container(error) }
    }

    private func add(_ bytes: UnsafeRawBufferPointer) throws(CFBError) {
        guard bytes.count <= Self.largestWrite else { throw .streamTooLarge }
        if written == 0, held.count + bytes.count < CFBSector.miniStreamCutoff {
            held += bytes
            return
        }
        if !held.isEmpty {
            let first = held
            held = []
            try put(first, at: version.sectorBytes)
            written = first.count
        }
        try output.write(bytes, at: version.sectorBytes + written)
        written += bytes.count
    }

    /// Writes everything but the large stream. `root` names every stream, the large one once if it got any bytes.
    func finish(root: [CFBNode]) throws(CFBError) {
        let directory = try CFBDirectoryPlan(root: root)
        try checkLargeStream(in: directory)
        let small = directory.entries.map { smallBytes(of: $0.node) }
        let layout = try CFBLayout.plan(
            largeStream: written == 0 ? nil : written, smallStreams: small.map { $0?.count ?? 0 },
            entries: directory.entries.count + 1, version: version)
        guard layout.fileBytes <= OfficeLimits.containerBytes else { throw .tooLarge }

        let tail = version.sectorBytes + written
        try put([UInt8](repeating: 0, count: written.rounded(upTo: version.sectorBytes) - written), at: tail)
        let miniStream = small.flatMap { bytes in
            (bytes ?? []).padded(to: (bytes?.count ?? 0).rounded(upTo: CFBSector.miniBytes))
        }
        try put(miniStream, sectors: layout.miniStream)
        try put(miniFAT(small, layout), sectors: layout.miniFAT)
        try put(entries(directory, small, layout), sectors: layout.directory)
        try put(fat(layout), sectors: layout.fat)
        try put(difat(layout), sectors: layout.difat)
        try put(header(layout).encoded(), at: 0)
    }

    private func checkLargeStream(in directory: CFBDirectoryPlan) throws(CFBError) {
        let count = directory.entries.filter { if case .largeStream = $0.node { true } else { false } }.count
        guard count == 1 || (count == 0 && written == 0 && held.isEmpty) else { throw .noSuchStream }
    }

    /// The bytes that go into the mini stream; nil for a storage and for a large stream with its own sectors.
    private func smallBytes(of node: CFBNode) -> [UInt8]? {
        switch node {
        case .storage: nil
        case .stream(_, let bytes): bytes
        case .largeStream: written == 0 ? held : nil
        }
    }

    private func put(_ bytes: [UInt8], at offset: Int) throws(CFBError) {
        let result = bytes.withUnsafeBytes { raw in
            Result { () throws(CFBError) in try output.write(raw, at: offset) }
        }
        try result.get()
    }

    /// Writes a part at its sectors, zeros after it up to the last one's end.
    private func put(_ bytes: [UInt8], sectors: Range<Int>) throws(CFBError) {
        let offset = (1 + sectors.lowerBound) * version.sectorBytes
        try put(bytes.padded(to: sectors.count * version.sectorBytes), at: offset)
    }
}

// MARK: - The tables

extension CFBWriter {
    private var wordsPerSector: Int { version.sectorBytes / 4 }

    /// Each sector of `range` linked to the next one, the last one closed.
    private func chain(_ range: Range<Int>) -> [UInt32] {
        range.isEmpty ? [] : range.dropFirst().map(UInt32.init) + [CFBSector.endOfChain]
    }

    private func encode(_ words: [UInt32], sectors: Int) -> [UInt8] {
        let unused = [UInt32](repeating: CFBSector.free, count: sectors * wordsPerSector - words.count)
        return (words + unused).flatMap { [UInt8](littleEndian: $0) }
    }

    private func miniFAT(_ small: [[UInt8]?], _ layout: CFBLayout) -> [UInt8] {
        let words = zip(small, layout.miniStarts).flatMap { bytes, start -> [UInt32] in
            guard let bytes, let start else { return [] }
            return chain(start..<(start + bytes.count.blocks(of: CFBSector.miniBytes)))
        }
        return encode(words, sectors: layout.miniFAT.count)
    }

    private func fat(_ layout: CFBLayout) -> [UInt8] {
        let words =
            [layout.large, layout.miniStream, layout.miniFAT, layout.directory].flatMap(chain)
            + layout.fat.map { _ in CFBSector.fat } + layout.difat.map { _ in CFBSector.difat }
        return encode(words, sectors: layout.fat.count)
    }

    /// The places of the FAT sectors the header has no room for; each sector's last word links to the next.
    private func difat(_ layout: CFBLayout) -> [UInt8] {
        let places = layout.fat.dropFirst(CFBHeader.fatLocationCount).map(UInt32.init)
        let links = chain(layout.difat)
        let words = links.enumerated().flatMap { index, link -> [UInt32] in
            let named = places.dropFirst(index * (wordsPerSector - 1)).prefix(wordsPerSector - 1)
            let unused = [UInt32](repeating: CFBSector.free, count: wordsPerSector - 1 - named.count)
            return named + unused + [link]
        }
        return encode(words, sectors: layout.difat.count)
    }

    private func entries(_ directory: CFBDirectoryPlan, _ small: [[UInt8]?], _ layout: CFBLayout) -> [UInt8] {
        let root = CFBDirectoryEntry(
            kind: .root, name: try? CFBName("Root Entry"), child: directory.rootChild,
            start: Self.start(layout.miniStream), size: UInt64(layout.miniSectors * CFBSector.miniBytes))
        let others = zip(directory.entries, zip(small, layout.miniStarts)).map { entry, place in
            self.entry(entry, bytes: place.0, miniStart: place.1, layout)
        }
        let used = [root] + others
        let places = layout.directory.count * version.sectorBytes / CFBDirectoryEntry.byteCount
        let unused = [CFBDirectoryEntry](repeating: .unused, count: places - used.count)
        return (used + unused).flatMap { $0.encoded() }
    }

    private func entry(
        _ entry: CFBDirectoryPlan.Entry, bytes: [UInt8]?, miniStart: Int?, _ layout: CFBLayout
    ) -> CFBDirectoryEntry {
        let (start, size): (UInt32, Int) =
            if case .storage = entry.node {
                (0, 0)
            } else if let bytes {
                (miniStart.map(UInt32.init) ?? CFBSector.endOfChain, bytes.count)
            } else {
                (Self.start(layout.large), written)
            }
        let kind: CFBDirectoryEntry.Kind = if case .storage = entry.node { .storage } else { .stream }
        return CFBDirectoryEntry(
            kind: kind, name: entry.node.name, isRed: entry.isRed, left: entry.left, right: entry.right,
            child: entry.child, start: start, size: UInt64(size))
    }

    private static func start(_ range: Range<Int>) -> UInt32 {
        range.isEmpty ? CFBSector.endOfChain : UInt32(range.lowerBound)
    }

    private func header(_ layout: CFBLayout) -> CFBHeader {
        CFBHeader(
            version: version, directorySectors: UInt32(layout.directory.count),
            fatSectors: UInt32(layout.fat.count), firstDirectorySector: UInt32(layout.directory.lowerBound),
            firstMiniFATSector: Self.start(layout.miniFAT), miniFATSectors: UInt32(layout.miniFAT.count),
            firstDIFATSector: Self.start(layout.difat), difatSectors: UInt32(layout.difat.count),
            fatLocations: layout.fat.map(UInt32.init))
    }
}
