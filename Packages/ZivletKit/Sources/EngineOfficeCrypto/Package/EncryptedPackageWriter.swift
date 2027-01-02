/// The streams of an encrypted Office file ([MS-OFFCRYPTO] 2.3.4).
enum OfficeStream {
    static let package = "EncryptedPackage"
    static let info = "EncryptionInfo"
}

/// Writes a locked Office file: the encrypted package, `EncryptionInfo` and the data spaces in one compound file,
/// version 3 or 4 by the package's size.
final class EncryptedPackageWriter {
    private let container: CFBWriter
    /// Takes the package's bytes in order.
    let encryptor: AgileEncryptor

    /// Starts a file for a package of `packageBytes` bytes; this runs the slow hash. `version` is for the tests.
    init(
        packageBytes: Int, password: SecureBytes, to output: any CFBOutput, version: CFBVersion? = nil,
        parameters: AgileEncryptor.Parameters = .product, isCancelled: @escaping () -> Bool
    ) throws(OfficeCryptoError) {
        guard packageBytes <= OfficeLimits.packageBytes else { throw .tooLarge }
        let streamBytes = AgileSegment.sizeBytes + packageBytes.rounded(upTo: AESCipher.blockBytes)
        container = CFBWriter(output: output, version: version ?? .forStream(bytes: streamBytes))
        encryptor = try AgileEncryptor(
            packageBytes: packageBytes, password: password, parameters: parameters, sink: container,
            isCancelled: isCancelled)
    }

    /// Ends the file once the encryptor has the whole package.
    func finish() throws(OfficeCryptoError) {
        let info = EncryptionInfoReader.agileStream(try encryptor.finish())
        do {
            try container.finish(root: [
                .largeStream(try CFBName(OfficeStream.package)),
                .stream(try CFBName(OfficeStream.info), info),
                try DataSpaces.storage(),
            ])
        } catch {
            throw .container(error)
        }
    }

    /// Locks a whole mapped package.
    static func write(
        _ input: MappedInput, password: SecureBytes, to output: any CFBOutput, version: CFBVersion? = nil,
        parameters: AgileEncryptor.Parameters = .product, isCancelled: @escaping () -> Bool
    ) throws(OfficeCryptoError) {
        let writer = try EncryptedPackageWriter(
            packageBytes: input.count, password: password, to: output, version: version, parameters: parameters,
            isCancelled: isCancelled)
        try input.write(to: writer.encryptor)
        try writer.finish()
    }
}
