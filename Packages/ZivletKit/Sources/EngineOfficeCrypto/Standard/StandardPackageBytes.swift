/// The package inside an Office 2007 file, decrypted where it is read: in ECB mode every block stands alone. It keeps
/// the last segment, since a check reads most places in order.
final class StandardPackageBytes<Stream: PackageStream>: PackageBytes {
    let count: Int
    private let decryptor: StandardDecryptor
    private var stream: Stream
    private let cipherText = SecureBytes(count: AgileSegment.byteCount)
    private let plain = SecureBytes(count: AgileSegment.byteCount)
    private var held: Int?

    init(_ decryptor: StandardDecryptor, _ stream: Stream) throws(OfficeCryptoError) {
        self.decryptor = decryptor
        self.stream = stream
        count = try PackageSize.read(&self.stream)
    }

    func fill(_ buffer: UnsafeMutableRawBufferPointer, from offset: Int) throws(OfficeCryptoError) {
        guard offset >= 0, buffer.count <= count - offset else { throw .damaged }
        var done = 0
        while done < buffer.count {
            let place = offset + done
            try hold(place / AgileSegment.byteCount)
            let within = place % AgileSegment.byteCount
            let size = min(AgileSegment.byteCount - within, buffer.count - done)
            plain.withBytes { bytes in
                UnsafeMutableRawBufferPointer(rebasing: buffer[done..<(done + size)])
                    .copyMemory(from: UnsafeRawBufferPointer(rebasing: bytes[within..<(within + size)]))
            }
            done += size
        }
    }

    private func hold(_ segment: Int) throws(OfficeCryptoError) {
        guard held != segment else { return }
        held = nil
        let start = segment * AgileSegment.byteCount
        stream.move(to: AgileSegment.sizeBytes + start)
        try decryptor.decryptNext(
            min(AgileSegment.byteCount, count - start), of: &stream, cipherText: cipherText, plain: plain)
        held = segment
    }
}
