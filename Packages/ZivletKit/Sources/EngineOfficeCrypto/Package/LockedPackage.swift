/// An encrypted Office file whose container and `EncryptionInfo` were read, before any password.
struct LockedPackage {
    private let info: EncryptionInfo
    private let stream: CFBStreamCursor

    init(_ reader: CFBReader) throws(OfficeCryptoError) {
        info = try OfficeProbe.info(reader)
        do { stream = try reader.largeStream(at: [OfficeStream.package]) } catch { throw .container(error) }
    }

    /// How many rounds of the slow hash the password takes.
    var rounds: Int {
        switch info {
        case .agile(let descriptor): descriptor.password.spinCount
        case .standard: StandardPasswordKey.rounds
        }
    }

    /// The length of the encrypted HMAC key, if the file has one.
    var hmacKeyBytes: Int? {
        guard case .agile(let descriptor) = info else { return nil }
        return descriptor.integrity.encryptedKey.count
    }

    /// Checks the password and then the whole package: an Agile file's HMAC, or, since Office 2007's encryption has
    /// none, that the package inside is a sound ZIP. Nothing decrypted leaves before that.
    func open(
        _ password: SecureBytes, isCancelled: () -> Bool, passed: (OpeningStep) -> Void = { _ in }
    ) throws(OfficeCryptoError) -> OpenedPackage {
        switch info {
        case .agile(let descriptor):
            let (decryptor, checked) = try AgileDecryptor.open(
                descriptor, stream, password: password, isCancelled: isCancelled, passed: passed)
            return OpenedPackage(byteCount: try checked.packageBytes(), content: .agile(decryptor, checked))
        case .standard(let info):
            let decryptor = try StandardDecryptor(info, password: password, isCancelled: isCancelled)
            passed(.password)
            let package = try StandardPackageBytes(decryptor, stream)
            try PackageCheck.check(package, isCancelled: isCancelled)
            passed(.content)
            return OpenedPackage(byteCount: package.count, content: .standard(decryptor, stream))
        }
    }
}

/// A package whose password was right and whose content passed its check. It can be decrypted any number of times.
struct OpenedPackage {
    fileprivate enum Content {
        case agile(AgileDecryptor, AgileDecryptor.CheckedStream<CFBStreamCursor>)
        case standard(StandardDecryptor, CFBStreamCursor)
    }

    let byteCount: Int
    private let content: Content

    fileprivate init(byteCount: Int, content: Content) { (self.byteCount, self.content) = (byteCount, content) }

    /// Gives `sink` the package, a segment at a time.
    func write(to sink: some LargeStreamSink, isCancelled: () -> Bool) throws(OfficeCryptoError) {
        switch content {
        case .agile(let decryptor, let stream): try decryptor.decrypt(stream, into: sink, isCancelled: isCancelled)
        case .standard(let decryptor, let stream): try decryptor.decrypt(stream, into: sink, isCancelled: isCancelled)
        }
    }
}
