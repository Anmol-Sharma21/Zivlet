import CArchive
import Darwin
import ZivletCore
import ZivletEngineKit

/// The bytes inside a compressed file, read to the very end and checked there. libarchive would unpack them on its own,
/// but it does not compare a gzip file's checksum, takes a broken later part for the end, and stops where a tar stops,
/// before the last check.
protocol UnpackedBytes: AnyObject {
    /// How much of the file has been used so far.
    var consumed: Int64 { get }
    /// The date a gzip file gives its contents; no other compression has one.
    var modified: timespec? { get }
    /// The next bytes, which last until the next call; nil at the end, when every check has passed.
    func next() throws(JobError) -> UnsafeRawBufferPointer?
}

/// Lends `UnpackedBytes` to libarchive, whose callbacks cannot throw: the error is kept, and told by the reader.
final class UnpackedSource {
    private static let failed = -1

    private let bytes: any UnpackedBytes
    private let archiveBytes: Int64
    private(set) var failure: JobError?
    private var position: Int64 = 0
    /// Where the last byte that is not zero ends, of all that was handed out.
    private(set) var contentEnd: Int64 = 0

    /// `archiveBytes` is the size on disk, which limits what may follow the archive inside.
    init(_ bytes: any UnpackedBytes, archiveBytes: Int64) {
        self.bytes = bytes
        self.archiveBytes = archiveBytes
    }

    var consumed: Int64 { bytes.consumed }
    var modified: timespec? { bytes.modified }

    /// The archive must not outlive this object, which it does not hold.
    func open(_ archive: OpaquePointer) -> Int32 {
        archive_read_open(
            archive, Unmanaged.passUnretained(self).toOpaque(), nil,
            { _, source, buffer in
                guard let source, let buffer else { return UnpackedSource.failed }
                return Unmanaged<UnpackedSource>.fromOpaque(source).takeUnretainedValue().lend(buffer)
            }, nil)
    }

    private func lend(_ buffer: UnsafeMutablePointer<UnsafeRawPointer?>) -> Int {
        guard failure == nil else { return Self.failed }
        do throws(JobError) {
            guard let part = try next() else { return 0 }
            buffer.pointee = part.baseAddress
            return part.count
        } catch {
            failure = error
            return Self.failed
        }
    }

    private func next() throws(JobError) -> UnsafeRawBufferPointer? {
        guard let part = try bytes.next() else { return nil }
        if let last = ZeroBytes.lastOther(in: part) { contentEnd = position + Int64(last) + 1 }
        position += Int64(part.count)
        return part
    }

    /// Reads what the archive inside had no use for, within the limits for what it did use. Call at its end.
    func finish() throws(JobError) {
        if let failure { throw failure }
        do throws(JobError) {
            var budget = ArchiveBudget(archiveBytes: archiveBytes, freeBytes: nil)
            try budget.beginEntry(packedSize: nil)
            let start = position
            while let part = try next() {
                let offset = position - start - Int64(part.count)
                try budget.willWrite(offset: offset, count: Int64(part.count), consumed: consumed)
            }
        } catch {
            failure = error
            throw error
        }
    }
}
