import Foundation
import ZivletCore
import ZivletEngineKit

/// Reads a ZIP's directory, and no file in it, to say whether it is locked.
public struct ArchiveInspector: ArchiveInspecting {
    private let watchdog: ArchiveWatchdog

    public init(watchdog: ArchiveWatchdog = .off) { self.watchdog = watchdog }

    public func inspect(_ file: URL) async -> ArchiveInspection {
        do throws(JobError) {
            return .read(
                try await ArchiveEngine.blocking(watchdog) { flag throws(JobError) in
                    try Self.facts(of: ArchiveSource(file, .zip, flag: flag), flag)
                })
        } catch {
            return .refused(error)
        }
    }

    /// Names and sizes can be read without the password. Whether this kind of lock can be opened at all only shows
    /// when the data is asked for, so that is tried once, on the first locked file.
    static func facts(of source: ArchiveSource, _ flag: CancellationFlag) throws(JobError) -> ArchiveFacts {
        let reader = try source.open(flag: flag)
        var budget = ArchiveBudget(archiveBytes: source.byteCount, freeBytes: nil)
        var (entries, filled, encrypted, weak) = (0, 0, 0, 0)
        while let header = try reader.next() {
            if flag.isCancelled { throw .cancelled }
            try budget.beginEntry(packedSize: nil, isMetadata: header.entry.isMacMetadata)
            entries += 1
            guard header.entry.kind == .file, (header.entry.size ?? 0) != 0 else { continue }
            filled += 1
            guard header.entry.isEncrypted else { continue }
            encrypted += 1
            if header.isZipCrypto { weak += 1 }
            if encrypted == 1 { try checkItAsksForAPassword(reader) }
        }
        return ArchiveFacts(entryCount: entries, filledCount: filled, encryptedCount: encrypted, weakCount: weak)
    }

    private static func checkItAsksForAPassword(_ reader: LibArchiveReader) throws(JobError) {
        do throws(JobError) {
            _ = try reader.read()
        } catch {
            guard error == .passwordRequired else { throw error }
        }
    }
}
