import Foundation
import ZivletCore
import ZivletEngineKit

@testable import EngineArchive

/// One entry as the engine's reader sees it, with its data.
struct ReadEntry: Equatable {
    let path: String
    let kind: ArchiveEntry.Kind
    let data: Data
    let isEncrypted: Bool
    let mode: UInt16
    let modified: Int?
    let link: String?
}

/// Reads a whole archive the way the engine would.
func readAll(_ url: URL, as format: FormatID, password: JobSecret? = nil) throws(JobError) -> [ReadEntry] {
    let set = try LibArchiveSession.run { () throws(JobError) in
        try ArchiveSource(url, format, flag: CancellationFlag()).set
    }
    return try read(url, set, password)
}

func read(_ url: URL, _ set: ArchiveReaderSet, _ password: JobSecret? = nil) throws(JobError) -> [ReadEntry] {
    try LibArchiveSession.run { () throws(JobError) in
        let reader = try LibArchiveReader(url, set, password: password)
        var found: [ReadEntry] = []
        while let header = try reader.next() {
            var data = Data()
            // RAR5 gives up on the whole archive when a folder's data is asked for.
            let hasData = header.entry.kind == .file || (header.entry.size ?? 0) > 0
            while hasData, let block = try reader.read() {
                data.append(Data(count: max(0, Int(block.offset) - data.count)))
                data.append(contentsOf: block.bytes)
            }
            let entry = header.entry
            found.append(
                ReadEntry(
                    path: String(decoding: entry.path, as: UTF8.self), kind: entry.kind, data: data,
                    isEncrypted: entry.isEncrypted, mode: entry.mode & 0o7777, modified: header.modified?.tv_sec,
                    link: entry.linkTarget.map { String(decoding: $0, as: UTF8.self) }))
        }
        return found
    }
}
