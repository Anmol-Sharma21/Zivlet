import Darwin
import Foundation
import ZivletCore
import ZivletEngineKit
import zlib

/// Unpacks a gzip file with the system's zlib, which compares the checksum and the length of every part. Zeros may
/// follow the last part, as tapes and some tools leave them; anything else there is damage.
final class GzipStream: UnpackedBytes {
    private static let chunk = 64 * 1024
    private static let magic: [UInt8] = [0x1F, 0x8B, 8]
    /// 15 bits of window, and 16 for "gzip, with its header and its checks".
    private static let gzipWindowBits: Int32 = 15 + 16

    private enum Place {
        /// `start`: before a part. `padding`: only zeros may come. `end`: nothing came.
        case start, part, padding, end
    }

    private let file: Int32
    private let flag: CancellationFlag
    private let input = UnsafeMutablePointer<UInt8>.allocate(capacity: GzipStream.chunk)
    private let output = UnsafeMutablePointer<UInt8>.allocate(capacity: GzipStream.chunk)
    /// zlib remembers where these two are, so they stay in one place.
    private let stream = UnsafeMutablePointer<z_stream>.allocate(capacity: 1)
    private let header = UnsafeMutablePointer<gz_header>.allocate(capacity: 1)
    private var place = Place.part
    private var bytesRead: Int64 = 0
    private var isAtEnd = false

    /// Reads `file` from where it is; the caller closes it.
    init(_ file: Int32, flag: CancellationFlag) throws(JobError) {
        self.file = file
        self.flag = flag
        stream.initialize(to: z_stream())
        header.initialize(to: gz_header())
        let size = Int32(MemoryLayout<z_stream>.size)
        guard inflateInit2_(stream, Self.gzipWindowBits, ZLIB_VERSION, size) == Z_OK,
            inflateGetHeader(stream, header) == Z_OK
        else { throw .internalInvariant("zlib did not start.") }
        try fill()
        let start = UnsafeBufferPointer(start: input, count: min(Self.magic.count, Int(stream.pointee.avail_in)))
        guard start.elementsEqual(Self.magic) else { throw .unsupportedInput(.unknownFormat) }
    }

    deinit {
        inflateEnd(stream)
        input.deallocate()
        output.deallocate()
        stream.deallocate()
        header.deallocate()
    }

    var consumed: Int64 { bytesRead - Int64(stream.pointee.avail_in) }

    /// Zero means that the file gives none.
    var modified: timespec? {
        guard header.pointee.done == 1, header.pointee.time != 0 else { return nil }
        return timespec(tv_sec: Int(header.pointee.time), tv_nsec: 0)
    }

    func next() throws(JobError) -> UnsafeRawBufferPointer? {
        stream.pointee.next_out = output
        stream.pointee.avail_out = uInt(Self.chunk)
        while place != .end, stream.pointee.avail_out > 0 {
            try fill()
            switch place {
            case .start: try startPart()
            case .part: try unpack()
            case .padding: try skipZeros()
            case .end: break
            }
        }
        let count = Self.chunk - Int(stream.pointee.avail_out)
        return count == 0 ? nil : UnsafeRawBufferPointer(start: output, count: count)
    }

    /// Reads more of the file once all of what was read is used.
    private func fill() throws(JobError) {
        if flag.isCancelled { throw .cancelled }
        guard stream.pointee.avail_in == 0, !isAtEnd else { return }
        var count = read(file, input, Self.chunk)
        while count < 0, errno == EINTR { count = read(file, input, Self.chunk) }
        guard count >= 0 else { throw .unsupportedInput(.unreadable) }
        isAtEnd = count == 0
        bytesRead += Int64(count)
        stream.pointee.next_in = input
        stream.pointee.avail_in = uInt(count)
    }

    private func startPart() throws(JobError) {
        guard stream.pointee.avail_in > 0 else { return place = .end }
        guard stream.pointee.next_in.pointee != 0 else { return place = .padding }
        guard inflateReset(stream) == Z_OK else { throw .internalInvariant("zlib did not start again.") }
        place = .part
    }

    private func unpack() throws(JobError) {
        guard stream.pointee.avail_in > 0 || !isAtEnd else { throw .unsupportedInput(.archiveDamaged) }
        switch inflate(stream, Z_NO_FLUSH) {
        case Z_OK: break
        case Z_STREAM_END: place = .start
        case Z_MEM_ERROR: throw .unsupportedInput(.tooLarge)
        default: throw .unsupportedInput(.archiveDamaged)
        }
    }

    private func skipZeros() throws(JobError) {
        let rest = UnsafeBufferPointer(start: stream.pointee.next_in, count: Int(stream.pointee.avail_in))
        guard !rest.isEmpty else { return place = .end }
        guard rest.allSatisfy({ $0 == 0 }) else { throw .unsupportedInput(.archiveDamaged) }
        stream.pointee.avail_in = 0
    }
}
