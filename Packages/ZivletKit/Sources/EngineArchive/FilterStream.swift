import CArchive
import Darwin
import ZivletCore
import ZivletEngineKit

/// Unpacks a file with one of libarchive's own compressions. Those check what their format has to check, as long as
/// they are read to the end; but bzip2 and lz4 take a later part they do not recognise for the end, so what is left of
/// the file then must be zeros.
final class FilterStream: UnpackedBytes {
    private static let blockBytes = 64 * 1024
    /// The file itself and the one compression around its contents.
    private static let layers: Int32 = 2

    private let handle: OpaquePointer
    private let file: Int32
    private let byteCount: Int64
    private let flag: CancellationFlag
    private var isAtEnd = false

    let modified: timespec? = nil

    /// Reads `file` from where it is; the caller closes it, after this object is gone.
    init(_ file: Int32, _ filter: ArchiveReaderSet.Filter, byteCount: Int64, flag: CancellationFlag) throws(JobError) {
        guard let handle = archive_read_new() else { throw .internalInvariant("The archive library did not start.") }
        self.handle = handle
        self.file = file
        self.byteCount = byteCount
        self.flag = flag
        guard ArchiveReaderSet.enable(filter, on: handle) == ARCHIVE_OK,
            archive_read_support_format_raw(handle) == ARCHIVE_OK,
            archive_read_support_format_empty(handle) == ARCHIVE_OK
        else { throw .internalInvariant("The archive library lacks a compression Zivlet reads.") }
        guard archive_read_open_fd(handle, file, Self.blockBytes) == ARCHIVE_OK else { throw failure }
        guard archive_filter_count(handle) == Self.layers else { throw .unsupportedInput(.unknownFormat) }
        var entry: OpaquePointer?
        switch archive_read_next_header(handle, &entry) {
        case ARCHIVE_OK: break
        case ARCHIVE_EOF: isAtEnd = true
        default: throw failure
        }
    }

    deinit { archive_read_free(handle) }

    var consumed: Int64 { max(0, archive_filter_bytes(handle, -1)) }

    private var failure: JobError { LibArchiveError(handle).jobError() }

    func next() throws(JobError) -> UnsafeRawBufferPointer? {
        while !isAtEnd {
            if flag.isCancelled { throw .cancelled }
            var bytes: UnsafeRawPointer?
            var count = 0
            var offset: Int64 = 0
            let status = archive_read_data_block(handle, &bytes, &count, &offset)
            guard status == ARCHIVE_OK || status == ARCHIVE_EOF else { throw failure }
            isAtEnd = status == ARCHIVE_EOF
            if count > 0, let bytes { return UnsafeRawBufferPointer(start: bytes, count: count) }
        }
        try checkTheRest()
        return nil
    }

    private func checkTheRest() throws(JobError) {
        var place = consumed
        var buffer = [UInt8](repeating: 0, count: Self.blockBytes)
        while place < byteCount {
            if flag.isCancelled { throw .cancelled }
            let count = pread(file, &buffer, buffer.count, off_t(place))
            guard count > 0 else { throw .unsupportedInput(.unreadable) }
            guard buffer.prefix(count).allSatisfy({ $0 == 0 }) else { throw .unsupportedInput(.archiveDamaged) }
            place += Int64(count)
        }
    }
}
