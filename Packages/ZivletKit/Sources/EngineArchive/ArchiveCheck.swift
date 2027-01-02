import Foundation
import ZivletCore
import ZivletEngineKit

/// Reads a finished archive from end to end before it is published: every checksum the format has, every name as the
/// policy would write it, and the lock that should be there, or none.
enum ArchiveCheck {
    static func run(_ url: URL, _ format: FormatID, lock: LibArchiveWriter.Lock?, flag: CancellationFlag)
        throws(JobError)
    {
        let source = try ArchiveSource(url, format, flag: flag)
        guard !source.set.isOneFile else { throw .unsupportedInput(.archiveDamaged) }
        let reader = try source.open(lock?.password, flag: flag)
        var policy = ArchiveEntryPolicy(root: URL(filePath: "/"))
        var count = 0
        var written: [ArchiveDestination] = []
        var links: [ArchiveEntry] = []
        while let header = try reader.next() {
            if flag.isCancelled { throw .cancelled }
            guard isLocked(header, as: lock) else { throw .unsupportedInput(.archiveDamaged) }
            switch try policy.decide(header.entry) {
            case .write(let place), .copy(_, let place):
                guard isAsWritten(header.entry, place) else { throw .unsupportedInput(.archiveDamaged) }
                written.append(place)
            case .link: links.append(header.entry)
            case .skip: throw .unsupportedInput(.archiveDamaged)
            }
            count += 1
            guard header.entry.kind == .file else { continue }
            guard try length(reader, flag) == header.entry.size ?? 0 else { throw .unsupportedInput(.archiveDamaged) }
        }
        let kept = try policy.finishLinks(among: written)
        guard kept.count == links.count, kept.allSatisfy({ isAsWritten(links[$0.number], $0.destination) }) else {
            throw .unsupportedInput(.archiveDamaged)
        }
        guard count > 0, reader.endFlaw == nil else { throw .unsupportedInput(.archiveDamaged) }
    }

    /// Folders, links and empty files have nothing to encrypt.
    private static func isLocked(_ header: LibArchiveReader.Header, as lock: LibArchiveWriter.Lock?) -> Bool {
        guard let lock, header.entry.kind == .file, (header.entry.size ?? 0) > 0 else {
            return !header.entry.isEncrypted
        }
        return header.entry.isEncrypted && header.isZipCrypto == (lock.cipher == .zipCryptoWeak)
    }

    private static func isAsWritten(_ entry: ArchiveEntry, _ place: ArchiveDestination) -> Bool {
        entry.path == Array(place.relativePath.utf8) + (place.isFolder ? [UInt8(ascii: "/")] : [])
    }

    private static func length(_ reader: LibArchiveReader, _ flag: CancellationFlag) throws(JobError) -> Int64 {
        var length: Int64 = 0
        while let block = try reader.read() {
            if flag.isCancelled { throw .cancelled }
            length = block.offset + Int64(block.bytes.count)
        }
        return length
    }
}
