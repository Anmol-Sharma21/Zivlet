import Darwin
import Foundation
import ZivletCore
import ZivletEngineKit

/// An archive a job reads, perhaps more than once, with what was found out about it.
struct ArchiveSource {
    let url: URL
    let format: FormatID
    let set: ArchiveReaderSet
    /// The further volumes of a RAR set.
    let volumes: [URL]
    /// The size on disk, of all volumes.
    let byteCount: Int64
    /// The modification date for an entry that has none.
    let modified: timespec

    /// Endings that stand for a compressed tar, apart from ".tar." and the compression's own.
    private static let tarEndings: Set<String> = ["tgz", "taz", "tbz", "tbz2", "txz", "tzst", "tlz4"]

    /// Finds the way this file can be read: the first whose first header comes out. One whose name says that it holds a
    /// tar is not taken for a single file when that tar cannot be read. For any other name, a tar without entries is no
    /// tar: a file that starts with zeros, as disc images do, or an empty one looks just like it.
    init(_ url: URL, _ format: FormatID, volumes: [URL] = [], flag: CancellationFlag) throws(JobError) {
        var refusal = JobError.unsupportedInput(.unknownFormat)
        for set in ArchiveReaderSet.sets(for: format) {
            let byteCount: Int64
            do {
                let reader = try LibArchiveReader(url, volumes: volumes, set, flag: flag)
                let hasEntries = try reader.next() != nil
                guard hasEntries || !set.mayBeOneFile || Self.saysTar(url) else { continue }
                byteCount = reader.byteCount
            } catch {
                guard error == .unsupportedInput(.unknownFormat) else { throw error }
                refusal = error
                continue
            }
            guard !set.isOneFile || !Self.saysTar(url) else { throw .unsupportedInput(.archiveDamaged) }
            var info = stat()
            guard lstat(url.path, &info) == 0 else { throw .unsupportedInput(.unreadable) }
            (self.url, self.format, self.set, modified) = (url, format, set, info.st_mtimespec)
            (self.volumes, self.byteCount) = (volumes, byteCount)
            return
        }
        throw refusal
    }

    private static func saysTar(_ url: URL) -> Bool {
        tarEndings.contains(url.pathExtension.lowercased())
            || url.deletingPathExtension().pathExtension.lowercased() == "tar"
    }

    func open(_ password: JobSecret? = nil, flag: CancellationFlag) throws(JobError) -> LibArchiveReader {
        try LibArchiveReader(url, volumes: volumes, set, password: password, flag: flag)
    }

    /// The header as the rewrite sees it. A single compressed file has no name of its own that could be trusted, so its
    /// one entry is named after the archive: `notes.txt.gz` holds `notes.txt`.
    func entry(_ header: LibArchiveReader.Header) -> ArchiveEntry {
        guard set.isOneFile else { return header.entry }
        return ArchiveEntry(
            path: Array(url.deletingPathExtension().lastPathComponent.utf8), kind: .file, mode: 0o644,
            size: header.entry.size)
    }

    /// Whether the data of an entry that is left out is read all the same. In a ZIP it can be stepped over; elsewhere
    /// libarchive unpacks it to get past it, so it has to count against the budget.
    var readsWhatItSkips: Bool { format != .zip }
}
