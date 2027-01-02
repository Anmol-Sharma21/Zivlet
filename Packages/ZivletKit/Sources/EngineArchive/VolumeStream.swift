import Darwin
import ZivletCore
import ZivletEngineKit

/// The volumes of a set as one long file, which is how libarchive reads them.
final class VolumeStream: UnpackedBytes {
    private static let blockBytes = 64 * 1024

    private let files: [Int32]
    private let parts: [Range<Int64>]
    private let flag: CancellationFlag
    private var current = 0
    /// Where the next read in the current file starts; nil before its first.
    private var place: Int64?
    private var buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: blockBytes, alignment: 16)
    private(set) var consumed: Int64 = 0

    let modified: timespec? = nil

    /// Reads of each file what `parts` says. The files stay the caller's, to be closed after this.
    init(_ files: [Int32], parts: [Range<Int64>], flag: CancellationFlag) {
        self.files = files
        self.parts = parts
        self.flag = flag
    }

    deinit { buffer.deallocate() }

    func next() throws(JobError) -> UnsafeRawBufferPointer? {
        while current < files.count {
            if flag.isCancelled { throw .cancelled }
            let part = parts[current]
            let start = place ?? part.lowerBound
            let wanted = Int(min(Int64(buffer.count), part.upperBound - start))
            let count = pread(files[current], buffer.baseAddress, wanted, off_t(start))
            if count < 0 {
                if errno == EINTR { continue }
                throw .unsupportedInput(.unreadable)
            }
            guard count == 0 else {
                place = start + Int64(count)
                consumed += Int64(count)
                return UnsafeRawBufferPointer(rebasing: buffer[..<count])
            }
            current += 1
            place = nil
        }
        return nil
    }
}
