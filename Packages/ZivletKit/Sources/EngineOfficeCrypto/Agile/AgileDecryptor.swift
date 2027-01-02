/// What a locked file has passed while it is opened, in this order.
enum OpeningStep {
    /// The file's own check of the password.
    case password
    /// The HMAC or, in an Office 2007 file, the soundness of the ZIP inside.
    case content
}

/// Opens an Agile package in a fixed order: the password first, which reads no byte of the package; then the
/// HMAC over the whole stream; then, and only with a stream that passed, the decryption.
final class AgileDecryptor {
    /// A stream whose HMAC is right. Only `checkIntegrity` makes one, and `decrypt` takes nothing else.
    struct CheckedStream<Stream: PackageStream> {
        fileprivate let stream: Stream

        /// The size of the package inside. The HMAC says who made the stream, not that its sizes fit.
        func packageBytes() throws(OfficeCryptoError) -> Int {
            var copy = stream
            return try PackageSize.read(&copy)
        }
    }

    /// How much of the stream one HMAC step reads.
    private static let hmacStepBytes = 65_536

    private let descriptor: AgileDescriptor
    let packageKey: SecureBytes

    /// The password first, then the HMAC; a wrong password reads nothing of the stream. `passed` hears of each.
    static func open<Stream: PackageStream>(
        _ descriptor: AgileDescriptor, _ stream: Stream, password: SecureBytes, isCancelled: () -> Bool,
        passed: (OpeningStep) -> Void = { _ in }
    ) throws(OfficeCryptoError) -> (AgileDecryptor, CheckedStream<Stream>) {
        let decryptor = try AgileDecryptor(descriptor, password: password, isCancelled: isCancelled)
        passed(.password)
        let checked = try decryptor.checkIntegrity(stream, isCancelled: isCancelled)
        passed(.content)
        return (decryptor, checked)
    }

    /// Runs the slow hash and checks the password.
    init(
        _ descriptor: AgileDescriptor, password: SecureBytes, isCancelled: () -> Bool
    ) throws(OfficeCryptoError) {
        self.descriptor = descriptor
        packageKey = try descriptor.password.open(
            password: password, packageKeyBytes: descriptor.keyData.keyBytes, isCancelled: isCancelled)
    }

    /// Reads the whole stream once and compares its HMAC in constant time.
    func checkIntegrity<Stream: PackageStream>(
        _ stream: Stream, isCancelled: () -> Bool
    ) throws(OfficeCryptoError) -> CheckedStream<Stream> {
        let expected = try descriptor.integrity.opened(packageKey: packageKey, keyData: descriptor.keyData)
        let hmac = HMACStream(descriptor.keyData.hash, key: expected.key)
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: Self.hmacStepBytes, alignment: 16)
        defer { buffer.deallocate() }
        var cursor = stream
        while true {
            guard !isCancelled() else { throw .cancelled }
            let count = cursor.read(into: buffer)
            guard count > 0 else { break }
            hmac.update(UnsafeRawBufferPointer(rebasing: buffer[0..<count]))
        }
        guard SecureBytes(hmac.finish()).matches(expected.value) else { throw .integrityFailed }
        return CheckedStream(stream: stream)
    }

    /// Gives `sink` the package, a segment at a time. The HMAC says who made the stream, not that it has a sound
    /// shape, so its sizes are checked here.
    func decrypt<Stream: PackageStream>(
        _ checked: CheckedStream<Stream>, into sink: some LargeStreamSink, isCancelled: () -> Bool
    ) throws(OfficeCryptoError) {
        var stream = checked.stream
        let packageBytes = try PackageSize.read(&stream)
        let cipherText = SecureBytes(count: AgileSegment.byteCount)
        let plain = SecureBytes(count: AgileSegment.byteCount)
        for (index, start) in stride(from: 0, to: packageBytes, by: AgileSegment.byteCount).enumerated() {
            if index.isMultiple(of: AgileSegment.perCheck), isCancelled() { throw .cancelled }
            let count = min(AgileSegment.byteCount, packageBytes - start)
            let iv = AgileSegment.iv(index, descriptor.keyData)
            try stream.decryptNext(
                count, key: packageKey, iv: iv, cipherText: cipherText, plain: plain, into: sink)
        }
    }
}

/// The eight bytes before the encrypted package, in both encryptions ([MS-OFFCRYPTO] 2.3.4.4).
enum PackageSize {
    /// Reads the package's size from the stream's start and checks it: the rest must hold the package's whole
    /// blocks, and may be longer.
    static func read(_ stream: inout some PackageStream) throws(OfficeCryptoError) -> Int {
        var bytes = [UInt8](repeating: 0, count: AgileSegment.sizeBytes)
        let count = bytes.withUnsafeMutableBytes { stream.read(into: $0) }
        let body = stream.length - AgileSegment.sizeBytes
        guard count == bytes.count, let size = bytes.littleEndian(UInt64.self, at: 0), size <= UInt64(max(0, body)),
            Int(size).rounded(upTo: AESCipher.blockBytes) <= body
        else { throw .damaged }
        guard size <= UInt64(OfficeLimits.packageBytes) else { throw .tooLarge }
        return Int(size)
    }
}

extension PackageStream {
    /// Reads and decrypts the whole blocks that hold the next `count` bytes, and gives `sink` those bytes. With no
    /// `iv` the mode is ECB. Both buffers hold a segment and are the caller's, so a long stream needs only two.
    mutating func decryptNext(
        _ count: Int, key: SecureBytes, iv: [UInt8]?, cipherText: SecureBytes, plain: SecureBytes,
        into sink: some LargeStreamSink
    ) throws(OfficeCryptoError) {
        try decryptNext(count, key: key, iv: iv, cipherText: cipherText, plain: plain)
        try plain.withBytes { (bytes) throws(OfficeCryptoError) in
            try sink.write(UnsafeRawBufferPointer(rebasing: bytes[0..<count]))
        }
    }

    /// The same, leaving the bytes in `plain`.
    mutating func decryptNext(
        _ count: Int, key: SecureBytes, iv: [UInt8]?, cipherText: SecureBytes, plain: SecureBytes
    ) throws(OfficeCryptoError) {
        let whole = count.rounded(upTo: AESCipher.blockBytes)
        let got = cipherText.withMutableBytes { read(into: UnsafeMutableRawBufferPointer(rebasing: $0[0..<whole])) }
        guard got == whole else { throw .damaged }
        try cipherText.withBytes { (source) throws(OfficeCryptoError) in
            try plain.withMutableBytes { (target) throws(OfficeCryptoError) in
                try AESCipher.run(
                    .decrypt, key: key, iv: iv, UnsafeRawBufferPointer(rebasing: source[0..<whole]), into: target)
            }
        }
    }
}
