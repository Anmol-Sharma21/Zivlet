/// Opens an Office 2007 package. The password is checked first, as with Agile; the format has no HMAC, so a changed
/// package is not noticed here: `PackageCheck` reads the ZIP inside before anything is written.
final class StandardDecryptor {
    private let key: SecureBytes

    /// Runs the slow hash and checks the password ([MS-OFFCRYPTO] 2.3.4.9).
    init(_ info: StandardInfo, password: SecureBytes, isCancelled: () -> Bool) throws(OfficeCryptoError) {
        key = try StandardPasswordKey.derive(
            password: password, salt: info.salt, keyBytes: info.keyBytes, isCancelled: isCancelled)
        let verifier = try AESCipher.unwrap(info.encryptedVerifier, key: key, iv: nil)
        let expected = try AESCipher.unwrap(info.encryptedVerifierHash, key: key, iv: nil)
            .resized(to: OfficeHash.sha1.byteCount)
        guard OfficeHash.sha1.digest(verifier).matches(expected) else { throw .wrongPassword }
    }

    /// Decrypts the stream's next `count` bytes into `plain`.
    func decryptNext(
        _ count: Int, of stream: inout some PackageStream, cipherText: SecureBytes, plain: SecureBytes
    ) throws(OfficeCryptoError) {
        try stream.decryptNext(count, key: key, iv: nil, cipherText: cipherText, plain: plain)
    }

    /// Gives `sink` the package, 4,096 bytes at a time.
    func decrypt(
        _ package: some PackageStream, into sink: some LargeStreamSink, isCancelled: () -> Bool
    ) throws(OfficeCryptoError) {
        var stream = package
        let packageBytes = try PackageSize.read(&stream)
        let cipherText = SecureBytes(count: AgileSegment.byteCount)
        let plain = SecureBytes(count: AgileSegment.byteCount)
        for (index, start) in stride(from: 0, to: packageBytes, by: AgileSegment.byteCount).enumerated() {
            if index.isMultiple(of: AgileSegment.perCheck), isCancelled() { throw .cancelled }
            let count = min(AgileSegment.byteCount, packageBytes - start)
            try stream.decryptNext(count, key: key, iv: nil, cipherText: cipherText, plain: plain, into: sink)
        }
    }
}
