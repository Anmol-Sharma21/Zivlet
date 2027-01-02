import Compression
import Foundation

/// The bytes of a package, at any place.
protocol PackageBytes {
    var count: Int { get }
    /// Fills `buffer` from `offset` on.
    func fill(_ buffer: UnsafeMutableRawBufferPointer, from offset: Int) throws(OfficeCryptoError)
}

extension PackageBytes {
    /// A small part of them, for the ZIP's own tables.
    fileprivate func bytes(in range: Range<Int>) throws(OfficeCryptoError) -> [UInt8] {
        let bytes = SecureBytes(count: range.count)
        try bytes.withMutableBytes { (buffer) throws(OfficeCryptoError) in
            try fill(buffer, from: range.lowerBound)
        }
        return bytes.copy()
    }
}

extension FileBytes: PackageBytes {
    func fill(_ buffer: UnsafeMutableRawBufferPointer, from offset: Int) throws(OfficeCryptoError) {
        guard read(at: offset, into: buffer) else { throw .container(.truncated) }
    }
}

/// Reads a whole ZIP package and compares every part with its checksum. Office 2007's encryption has no integrity
/// check of its own, so this is how a changed or damaged file is noticed before anything of it is written. The
/// package is what Office makes: one disk, parts stored or deflated, no ZIP encryption and no ZIP64, which 128 MB
/// never need; only a local header may still give its sizes that way, as writers do that do not know them yet. Anything else is refused as `integrityFailed`.
enum PackageCheck {
    /// Every OPC package has this part.
    private static let contentTypes = Array("[content_types].xml".utf8)

    static func check(_ package: some PackageBytes, isCancelled: () -> Bool) throws(OfficeCryptoError) {
        let directory = try ZipDirectory(package)
        guard directory.parts.contains(where: { $0.lowercasedName == contentTypes }) else { throw .integrityFailed }
        let reader = ZipPartReader(package: package, end: directory.start)
        for part in directory.parts { try reader.check(part, isCancelled: isCancelled) }
    }
}

/// One entry of the central directory (APPNOTE.TXT 4.3.12).
struct ZipPart {
    static let fixedBytes = 46
    private static let signature: UInt32 = 0x0201_4B50

    let name: [UInt8]
    let isDeflated: Bool
    let checksum: UInt32
    let storedBytes: Int
    let byteCount: Int
    /// Where its local header starts.
    let header: Int
    /// The whole entry's size, with its name, extra fields and comment.
    let entryBytes: Int

    var lowercasedName: [UInt8] { name.map { (0x41...0x5A).contains($0) ? $0 | 0x20 : $0 } }

    init?(_ bytes: [UInt8], at start: Int) {
        func short(_ offset: Int) -> Int? { bytes.littleEndian(UInt16.self, at: start + offset).map(Int.init) }
        func long(_ offset: Int) -> UInt32? { bytes.littleEndian(UInt32.self, at: start + offset) }
        guard long(0) == Self.signature, let flags = short(8), flags & 1 == 0, let method = short(10),
            let checksum = long(16), let stored = long(20), let size = long(24), let nameBytes = short(28),
            let extraBytes = short(30), let commentBytes = short(32), let header = long(42)
        else { return nil }
        let end = start + Self.fixedBytes + nameBytes
        guard method == 0 || method == 8, nameBytes > 0, end <= bytes.count, method == 8 || stored == size else {
            return nil
        }
        name = Array(bytes[(start + Self.fixedBytes)..<end])
        isDeflated = method == 8
        self.checksum = checksum
        (storedBytes, byteCount, self.header) = (Int(stored), Int(size), Int(header))
        entryBytes = Self.fixedBytes + nameBytes + extraBytes + commentBytes
    }
}

/// The central directory, found from the package's end (4.3.16).
struct ZipDirectory {
    private static let endBytes = 22
    private static let endSignature = Data([0x50, 0x4B, 5, 6])
    private static let longestComment = 65_535
    /// Far more than the directory of any document takes.
    private static let largestDirectory = 16_000_000
    /// A package of 128 MB that unpacks to more than this was made to do harm.
    private static let largestContent = 4_000_000_000

    let parts: [ZipPart]
    /// Where the directory starts: no part reaches past it.
    let start: Int

    init(_ package: some PackageBytes) throws(OfficeCryptoError) {
        let tail = try package.bytes(
            in: max(0, package.count - Self.endBytes - Self.longestComment)..<package.count)
        guard let end = Self.end(in: tail), let entries = tail.littleEndian(UInt16.self, at: end + 10),
            tail.littleEndian(UInt32.self, at: end + 4) == 0, tail.littleEndian(UInt16.self, at: end + 8) == entries,
            let size = tail.littleEndian(UInt32.self, at: end + 12), size <= UInt32(Self.largestDirectory),
            let offset = tail.littleEndian(UInt32.self, at: end + 16),
            Int(offset) + Int(size) <= package.count - tail.count + end
        else { throw .integrityFailed }
        start = Int(offset)
        parts = try Self.parts(try package.bytes(in: start..<(start + Int(size))), count: Int(entries))
        // Parts that share their bytes could make a small package endless.
        guard parts.reduce(0, { $0 + $1.storedBytes }) <= start,
            parts.reduce(0, { $0 + $1.byteCount }) <= Self.largestContent
        else { throw .integrityFailed }
    }

    /// The end record: the last one whose comment ends with the package.
    private static func end(in tail: [UInt8]) -> Int? {
        let bytes = Data(tail)
        var end = tail.count
        while let place = bytes.lastRange(of: endSignature, in: 0..<end)?.lowerBound {
            let comment = tail.littleEndian(UInt16.self, at: place + 20).map(Int.init)
            if comment == tail.count - place - endBytes { return place }
            end = place
        }
        return nil
    }

    private static func parts(_ bytes: [UInt8], count: Int) throws(OfficeCryptoError) -> [ZipPart] {
        var parts: [ZipPart] = []
        var offset = 0
        for _ in 0..<count {
            guard let part = ZipPart(bytes, at: offset) else { throw .integrityFailed }
            parts.append(part)
            offset += part.entryBytes
        }
        guard offset == bytes.count else { throw .integrityFailed }
        return parts
    }
}

/// Unpacks parts only to compare them with their checksums. Its buffers hold the user's text and are wiped.
final class ZipPartReader<Package: PackageBytes> {
    private static var localBytes: Int { 30 }
    private static var localSignature: UInt32 { 0x0403_4B50 }
    private static var bufferBytes: Int { 65_536 }
    private static var zip64: UInt16 { 1 }
    /// A 32-bit size that is in the extra field instead.
    private static var inExtraField: UInt32 { .max }

    private let package: Package
    private let end: Int
    private let input = SecureBytes(count: ZipPartReader.bufferBytes)
    private let output = SecureBytes(count: ZipPartReader.bufferBytes)

    init(package: Package, end: Int) { (self.package, self.end) = (package, end) }

    func check(_ part: ZipPart, isCancelled: () -> Bool) throws(OfficeCryptoError) {
        let stored = try storedRange(of: part)
        let found =
            try part.isDeflated
            ? inflated(stored, atMost: part.byteCount, isCancelled: isCancelled)
            : copied(stored, isCancelled: isCancelled)
        guard found.count == part.byteCount, found.checksum.value == part.checksum else { throw .integrityFailed }
    }

    /// Where the part's bytes lie, by its local header (4.3.7), which must name the same part.
    private func storedRange(of part: ZipPart) throws(OfficeCryptoError) -> Range<Int> {
        guard part.header + Self.localBytes + part.name.count <= end else { throw .integrityFailed }
        let header = try package.bytes(in: part.header..<(part.header + Self.localBytes + part.name.count))
        guard header.littleEndian(UInt32.self, at: 0) == Self.localSignature,
            header.littleEndian(UInt16.self, at: 8) == (part.isDeflated ? 8 : 0),
            header.littleEndian(UInt16.self, at: 26).map(Int.init) == part.name.count,
            let extra = header.littleEndian(UInt16.self, at: 28), Array(header[Self.localBytes...]) == part.name
        else { throw .integrityFailed }
        let start = part.header + header.count + Int(extra)
        guard start + part.storedBytes <= end, try isSame(header, extra: (start - Int(extra))..<start, as: part)
        else { throw .integrityFailed }
        return start..<(start + part.storedBytes)
    }

    /// Whether the local header repeats the checksum and the sizes; one written before they were known leaves them
    /// for after the part (4.4.4, bit 3).
    private func isSame(
        _ header: [UInt8], extra: Range<Int>, as part: ZipPart
    ) throws(OfficeCryptoError) -> Bool {
        guard header.littleEndian(UInt16.self, at: 6).map({ $0 & 8 == 0 }) == true else { return true }
        let sizes = [22, 18].map { header.littleEndian(UInt32.self, at: $0) }
        let wanted = [part.byteCount, part.storedBytes]
        guard header.littleEndian(UInt32.self, at: 14) == part.checksum else { return false }
        guard sizes.contains(Self.inExtraField) else { return sizes.map { $0.map(Int.init) } == wanted }
        let long = Self.longSizes(try package.bytes(in: extra))
        return long == wanted.map(UInt64.init)
            && zip(sizes, wanted).allSatisfy { $0 == Self.inExtraField || $0.map(Int.init) == $1 }
    }

    /// The whole and the stored size in a ZIP64 extra field, which in a local header always has both (4.5.3).
    private static func longSizes(_ extra: [UInt8]) -> [UInt64]? {
        var offset = 0
        while let id = extra.littleEndian(UInt16.self, at: offset),
            let count = extra.littleEndian(UInt16.self, at: offset + 2), offset + 4 + Int(count) <= extra.count
        {
            if id == zip64, count >= 16, let whole = extra.littleEndian(UInt64.self, at: offset + 4),
                let stored = extra.littleEndian(UInt64.self, at: offset + 12)
            {
                return [whole, stored]
            }
            offset += 4 + Int(count)
        }
        return nil
    }

    private struct Found {
        var count = 0
        var checksum = Checksum()
    }

    private func copied(_ range: Range<Int>, isCancelled: () -> Bool) throws(OfficeCryptoError) -> Found {
        var found = Found()
        for start in stride(from: range.lowerBound, to: range.upperBound, by: input.count) {
            guard !isCancelled() else { throw .cancelled }
            let count = try load(start, range)
            input.withBytes { found.checksum.update(UnsafeRawBufferPointer(rebasing: $0[0..<count])) }
            found.count += count
        }
        return found
    }

    private func load(_ start: Int, _ range: Range<Int>) throws(OfficeCryptoError) -> Int {
        let count = min(input.count, range.upperBound - start)
        try input.withMutableBytes { (buffer) throws(OfficeCryptoError) in
            try package.fill(UnsafeMutableRawBufferPointer(rebasing: buffer[0..<count]), from: start)
        }
        return count
    }

    /// Inflates the range (RFC 1951, the system's decoder) and stops as soon as more comes out than the part has.
    private func inflated(
        _ range: Range<Int>, atMost limit: Int, isCancelled: () -> Bool
    ) throws(OfficeCryptoError) -> Found {
        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { stream.deallocate() }
        guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK
        else { throw .integrityFailed }
        defer { compression_stream_destroy(stream) }
        stream.pointee.src_size = 0
        var found = Found()
        var next = range.lowerBound
        while true {
            guard !isCancelled() else { throw .cancelled }
            if stream.pointee.src_size == 0, next < range.upperBound {
                let count = try load(next, range)
                next += count
                input.withBytes { bytes in
                    bytes.bindMemory(to: UInt8.self).baseAddress.map { stream.pointee.src_ptr = $0 }
                }
                stream.pointee.src_size = count
            }
            let isLast = next == range.upperBound
            let (status, moved) = step(stream, isLast: isLast, &found)
            guard found.count <= limit else { throw .integrityFailed }
            if status == COMPRESSION_STATUS_END { break }
            guard status == COMPRESSION_STATUS_OK, moved || !isLast else { throw .integrityFailed }
        }
        guard stream.pointee.src_size == 0, next == range.upperBound else { throw .integrityFailed }
        return found
    }

    /// One call of the decoder, and whether it took or gave anything.
    private func step(
        _ stream: UnsafeMutablePointer<compression_stream>, isLast: Bool, _ found: inout Found
    ) -> (status: compression_status, moved: Bool) {
        let waiting = stream.pointee.src_size
        return output.withMutableBytes { buffer in
            guard let target = buffer.bindMemory(to: UInt8.self).baseAddress else {
                return (COMPRESSION_STATUS_ERROR, false)
            }
            stream.pointee.dst_ptr = target
            stream.pointee.dst_size = buffer.count
            let flags = isLast ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
            let status = compression_stream_process(stream, flags)
            let made = buffer.count - stream.pointee.dst_size
            found.checksum.update(UnsafeRawBufferPointer(rebasing: buffer[0..<made]))
            found.count += made
            return (status, made > 0 || stream.pointee.src_size < waiting)
        }
    }
}

/// ZIP's CRC-32.
struct Checksum {
    private static let table: [UInt32] = (0..<256).map { index in
        (0..<8).reduce(UInt32(index)) { value, _ in value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1 }
    }

    private var state = UInt32.max
    var value: UInt32 { ~state }

    mutating func update(_ bytes: UnsafeRawBufferPointer) {
        state = Self.table.withUnsafeBufferPointer { table in
            bytes.reduce(state) { table[Int(UInt8(truncatingIfNeeded: $0) ^ $1)] ^ ($0 >> 8) }
        }
    }
}
