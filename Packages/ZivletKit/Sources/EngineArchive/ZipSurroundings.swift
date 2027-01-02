import Darwin
import ZivletCore
import ZivletEngineKit

/// What stands in a file before and after the ZIP that was read. A ZIP is read from its end, so of two that were joined
/// only the second is found; and a program that unpacks itself stands before its ZIP too, which is no loss.
struct ZipSurroundings {
    private static let localMark: [UInt8] = [0x50, 0x4B, 3, 4]
    private static let localBytes = 30
    private static let chunkBytes = 1 << 20
    private static let maxNameBytes = 4_096
    private static let maxVersion: UInt64 = 63
    /// The compression methods of PKWARE's APPNOTE, and 99 for AES.
    private static let methods = Set<UInt64>([0, 1, 2, 3, 4, 5, 6, 8, 9, 10, 12, 14, 16, 18, 19, 20]).union(93...99)

    /// Where the first file of the ZIP begins, by its directory.
    let start: Int64
    /// Where its end is, with its comment.
    let end: Int64

    func flaw(_ file: Int32, _ flag: CancellationFlag) throws(JobError) -> SkippedItems.Reason? {
        if try hasFilesBefore(file, flag) { return .leadingData }
        return try ZeroBytes.areFollowed(in: file, from: end, flag) ? .trailingData : nil
    }

    /// Whether another ZIP's file begins before this one: its mark with a header that makes sense. A program may hold the
    /// mark alone, to compare with.
    private func hasFilesBefore(_ file: Int32, _ flag: CancellationFlag) throws(JobError) -> Bool {
        var place: Int64 = 0
        while place < start {
            if flag.isCancelled { throw .cancelled }
            let count = Int(min(Int64(Self.chunkBytes), start - place))
            let chunk = RarBlocks.bytes(file, place, count)
            guard !chunk.isEmpty else { return false }
            if Self.marks(in: chunk).contains(where: { isHeader(file, at: place + Int64($0)) }) { return true }
            guard chunk.count == Self.chunkBytes else { return false }
            // A mark may lie across two chunks.
            place += Int64(chunk.count - Self.localMark.count + 1)
        }
        return false
    }

    private static func marks(in chunk: [UInt8]) -> [Int] {
        chunk.withUnsafeBytes { bytes in
            var found: [Int] = []
            guard let base = bytes.baseAddress else { return found }
            var at = 0
            while at < bytes.count, let hit = memmem(base + at, bytes.count - at, localMark, localMark.count) {
                let place = UnsafeRawPointer(hit) - base
                found.append(place)
                at = place + localMark.count
            }
            return found
        }
    }

    private func isHeader(_ file: Int32, at place: Int64) -> Bool {
        let header = RarBlocks.bytes(file, place, Self.localBytes)
        guard header.count == Self.localBytes else { return false }
        let (version, method) = (UInt64(header[4]), RarBlocks.number(header[8..<10]))
        let nameBytes = Int(RarBlocks.number(header[26..<28]))
        guard version <= Self.maxVersion, Self.methods.contains(method), (1...Self.maxNameBytes).contains(nameBytes),
            place + Int64(Self.localBytes + nameBytes) <= start
        else { return false }
        return !RarBlocks.bytes(file, place + Int64(Self.localBytes), nameBytes).contains(0)
    }
}
