import Foundation

/// The package to lock, mapped so its bytes take no heap.
struct MappedInput: Sendable {
    let bytes: Data

    var count: Int { bytes.count }

    init(mapping file: PrivateFile) throws(OfficeCryptoError) {
        do {
            bytes = try file.mapped(limit: OfficeLimits.packageBytes)
        } catch {
            throw error == .tooLarge ? .tooLarge : .container(error)
        }
    }

    init(bytes: Data) { self.bytes = bytes }

    /// Gives `sink` all bytes in order, at most a segment at a time.
    func write(to sink: some LargeStreamSink) throws(OfficeCryptoError) {
        try FileBytes(bytes).write(to: sink)
    }
}

extension FileBytes {
    /// Gives `sink` all bytes in order, at most a segment at a time.
    func write(to sink: some LargeStreamSink) throws(OfficeCryptoError) {
        let segment = SecureBytes(count: AgileSegment.byteCount)
        for start in stride(from: 0, to: count, by: AgileSegment.byteCount) {
            let size = min(AgileSegment.byteCount, count - start)
            try segment.withMutableBytes { (buffer) throws(OfficeCryptoError) in
                let piece = UnsafeMutableRawBufferPointer(rebasing: buffer[0..<size])
                guard read(at: start, into: piece) else { throw .container(.truncated) }
                try sink.write(UnsafeRawBufferPointer(piece))
            }
        }
    }
}
