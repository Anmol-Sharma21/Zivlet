import Darwin
import ZivletCore
import ZivletEngineKit

/// Finds what is not zero among zeros, which is how a TAR is filled up after its end.
enum ZeroBytes {
    private static let blockBytes = 1 << 20

    /// Where the last byte that is not zero is.
    static func lastOther(in bytes: UnsafeRawBufferPointer) -> Int? {
        guard let start = bytes.baseAddress, let first = bytes.first else { return nil }
        // Each byte equals the one before it, and the first is zero.
        if first == 0, memcmp(start, start + 1, bytes.count - 1) == 0 { return nil }
        return bytes.lastIndex { $0 != 0 }
    }

    /// Whether a file has anything else from `start` on. Holes are stepped over.
    static func areFollowed(in file: Int32, from start: Int64, _ flag: CancellationFlag) throws(JobError) -> Bool {
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: blockBytes, alignment: 16)
        defer { buffer.deallocate() }
        var place = start
        while true {
            if flag.isCancelled { throw .cancelled }
            let data = lseek(file, off_t(place), SEEK_DATA)
            if data < 0, errno == ENXIO { return false }
            // Not every file system knows its holes; then everything is read.
            place = max(place, Int64(data))
            let count = pread(file, buffer.baseAddress, buffer.count, off_t(place))
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { throw .unsupportedInput(.unreadable) }
            guard count > 0 else { return false }
            if lastOther(in: UnsafeRawBufferPointer(rebasing: buffer[..<count])) != nil { return true }
            place += Int64(count)
        }
    }
}
