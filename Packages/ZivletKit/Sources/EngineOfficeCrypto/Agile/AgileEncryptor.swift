/// Encrypts a package as it comes: takes its bytes in order, a segment at most at a time, and gives `sink`
/// the `EncryptedPackage` stream. It is a sink itself, so a decryptor can write straight into it and no plaintext
/// touches the disk. Every lock has a new package key, HMAC key, verifier and salts.
final class AgileEncryptor: LargeStreamSink {
    /// The strength of the encryption. The product uses `product` only; the tests make weaker files, which
    /// the reader must still open.
    struct Parameters: Sendable {
        let hash: OfficeHash
        let keyBits: Int
        let spinCount: Int

        static let product = Parameters(hash: .sha512, keyBits: 256, spinCount: 100_000)
        static let saltBytes = 16
    }

    private let sink: any LargeStreamSink
    private let isCancelled: () -> Bool
    private let packageBytes: Int
    private let keyData: AgileParameters
    private let encryptor: AgilePasswordEncryptor
    private let packageKey: SecureBytes
    private let hmacKey: SecureBytes
    private let hmac: HMACStream
    /// The segment being filled, and how much of it is.
    private let segment = SecureBytes(count: AgileSegment.byteCount)
    private var filled = 0
    private let cipherText = SecureBytes(count: AgileSegment.byteCount)
    private var index = 0
    private var taken = 0

    /// Derives the password's key, which takes the slow hash's time, then writes the package's size.
    init(
        packageBytes: Int, password: SecureBytes, parameters: Parameters = .product, sink: any LargeStreamSink,
        isCancelled: @escaping () -> Bool
    ) throws(OfficeCryptoError) {
        self.sink = sink
        self.isCancelled = isCancelled
        self.packageBytes = packageBytes
        func settings() throws(OfficeCryptoError) -> AgileParameters {
            let salt = try SecureBytes.random(Parameters.saltBytes).copy()
            return AgileParameters(salt: salt, keyBits: parameters.keyBits, hash: parameters.hash)
        }
        keyData = try settings()
        packageKey = try .random(keyData.keyBytes)
        hmacKey = try .random(parameters.hash.byteCount)
        hmac = HMACStream(parameters.hash, key: hmacKey)
        encryptor = try .seal(
            packageKey: packageKey, password: password, spinCount: parameters.spinCount, parameters: try settings(),
            isCancelled: isCancelled)
        try give(SecureBytes([UInt8](littleEndian: UInt64(packageBytes))), count: AgileSegment.sizeBytes)
    }

    /// Encrypts a whole mapped package.
    static func encrypt(
        _ input: MappedInput, password: SecureBytes, parameters: Parameters = .product, into sink: any LargeStreamSink,
        isCancelled: @escaping () -> Bool
    ) throws(OfficeCryptoError) -> AgileDescriptor {
        let encryptor = try AgileEncryptor(
            packageBytes: input.count, password: password, parameters: parameters, sink: sink,
            isCancelled: isCancelled)
        try input.write(to: encryptor)
        return try encryptor.finish()
    }

    func write(_ bytes: UnsafeRawBufferPointer) throws(OfficeCryptoError) {
        guard bytes.count <= packageBytes - taken else { throw .damaged }
        taken += bytes.count
        var rest = bytes[...]
        while !rest.isEmpty {
            let piece = rest.prefix(AgileSegment.byteCount - filled)
            segment.withMutableBytes { target in
                UnsafeMutableRawBufferPointer(rebasing: target[filled...])
                    .copyMemory(from: UnsafeRawBufferPointer(rebasing: piece))
            }
            filled += piece.count
            rest = rest.dropFirst(piece.count)
            if filled == AgileSegment.byteCount { try encryptSegment() }
        }
    }

    /// Encrypts what is left and returns everything a reader needs besides the password.
    func finish() throws(OfficeCryptoError) -> AgileDescriptor {
        guard taken == packageBytes else { throw .damaged }
        if filled > 0 { try encryptSegment() }
        let integrity = try AgileIntegrity.seal(
            value: hmac.finish(), hmacKey: hmacKey, packageKey: packageKey, keyData: keyData)
        return AgileDescriptor(keyData: keyData, integrity: integrity, password: encryptor)
    }

    /// Encrypts the segment, zeros after its bytes up to a whole block.
    private func encryptSegment() throws(OfficeCryptoError) {
        if index.isMultiple(of: AgileSegment.perCheck), isCancelled() { throw .cancelled }
        let count = filled.rounded(upTo: AESCipher.blockBytes)
        let iv = AgileSegment.iv(index, keyData)
        try segment.withMutableBytes { (plain) throws(OfficeCryptoError) in
            UnsafeMutableRawBufferPointer(rebasing: plain[filled..<count])
                .initializeMemory(as: UInt8.self, repeating: 0)
            try cipherText.withMutableBytes { (target) throws(OfficeCryptoError) in
                try AESCipher.run(
                    .encrypt, key: packageKey, iv: iv, UnsafeRawBufferPointer(rebasing: plain[0..<count]),
                    into: target)
            }
        }
        try give(cipherText, count: count)
        index += 1
        filled = 0
    }

    private func give(_ bytes: SecureBytes, count: Int) throws(OfficeCryptoError) {
        try bytes.withBytes { (raw) throws(OfficeCryptoError) in
            let piece = UnsafeRawBufferPointer(rebasing: raw[0..<count])
            hmac.update(piece)
            try sink.write(piece)
        }
    }
}
