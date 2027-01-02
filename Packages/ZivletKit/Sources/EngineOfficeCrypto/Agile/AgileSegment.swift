/// The package is encrypted in segments of 4,096 bytes, each with a vector of its own ([MS-OFFCRYPTO] 2.3.4.15).
enum AgileSegment {
    static let byteCount = 4_096
    /// The package's size in eight little-endian bytes, unencrypted before the first segment.
    static let sizeBytes = 8
    /// How many segments pass between two looks at the cancel flag.
    static let perCheck = 256

    static func iv(_ index: Int, _ keyData: AgileParameters) -> [UInt8] {
        AgileIV.make(salt: keyData.salt, blockKey: [UInt8](littleEndian: UInt32(index)), hash: keyData.hash)
    }
}

// MARK: - Integrity

extension AgileIntegrity {
    /// Encrypts the HMAC of the whole stream, and the key it was made with, with the package key
    /// ([MS-OFFCRYPTO] 2.3.4.14).
    static func seal(
        value: [UInt8], hmacKey: SecureBytes, packageKey: SecureBytes, keyData: AgileParameters
    ) throws(OfficeCryptoError) -> AgileIntegrity {
        AgileIntegrity(
            encryptedKey: try AESCipher.wrap(hmacKey, key: packageKey, iv: iv(AgileBlockKey.hmacKey, keyData)),
            encryptedValue: try AESCipher.wrap(
                SecureBytes(value), key: packageKey, iv: iv(AgileBlockKey.hmacValue, keyData)))
    }

    /// The HMAC's key and the value it must give. The key keeps the zeros that filled its last block: HMAC fills a
    /// short key with zeros anyway, and its true length is not in the file.
    func opened(
        packageKey: SecureBytes, keyData: AgileParameters
    ) throws(OfficeCryptoError) -> (key: SecureBytes, value: SecureBytes) {
        let key = try AESCipher.unwrap(encryptedKey, key: packageKey, iv: Self.iv(AgileBlockKey.hmacKey, keyData))
        let value = try AESCipher.unwrap(
            encryptedValue, key: packageKey, iv: Self.iv(AgileBlockKey.hmacValue, keyData))
        return (key, value.resized(to: keyData.hash.byteCount))
    }

    private static func iv(_ blockKey: [UInt8], _ keyData: AgileParameters) -> [UInt8] {
        AgileIV.make(salt: keyData.salt, blockKey: blockKey, hash: keyData.hash)
    }
}

// MARK: - Password

extension AgilePasswordEncryptor {
    /// Wraps `packageKey` for a password, with a check that tells a wrong password at once
    /// ([MS-OFFCRYPTO] 2.3.4.13).
    static func seal(
        packageKey: SecureBytes, password: SecureBytes, spinCount: Int, parameters: AgileParameters,
        isCancelled: () -> Bool
    ) throws(OfficeCryptoError) -> AgilePasswordEncryptor {
        let derived = try AgilePasswordKey(
            password: password, salt: parameters.salt, hash: parameters.hash, rounds: spinCount,
            isCancelled: isCancelled)
        defer { derived.wipe() }
        let iv = AgileIV.make(salt: parameters.salt)
        func wrap(_ secret: SecureBytes, _ blockKey: [UInt8]) throws(OfficeCryptoError) -> [UInt8] {
            try AESCipher.wrap(secret, key: derived.key(blockKey, bytes: parameters.keyBytes), iv: iv)
        }
        let verifier = try SecureBytes.random(parameters.salt.count)
        return AgilePasswordEncryptor(
            spinCount: spinCount, parameters: parameters,
            encryptedVerifierInput: try wrap(verifier, AgileBlockKey.verifierInput),
            encryptedVerifierHash: try wrap(parameters.hash.digest(verifier), AgileBlockKey.verifierHash),
            encryptedPackageKey: try wrap(packageKey, AgileBlockKey.packageKey))
    }

    /// The package key, when the password is right.
    func open(
        password: SecureBytes, packageKeyBytes: Int, isCancelled: () -> Bool
    ) throws(OfficeCryptoError) -> SecureBytes {
        let derived = try AgilePasswordKey(
            password: password, salt: parameters.salt, hash: parameters.hash, rounds: spinCount,
            isCancelled: isCancelled)
        defer { derived.wipe() }
        let iv = AgileIV.make(salt: parameters.salt)
        func unwrap(_ cipherText: [UInt8], _ blockKey: [UInt8]) throws(OfficeCryptoError) -> SecureBytes {
            try AESCipher.unwrap(cipherText, key: derived.key(blockKey, bytes: parameters.keyBytes), iv: iv)
        }
        let verifier = try unwrap(encryptedVerifierInput, AgileBlockKey.verifierInput)
            .resized(to: parameters.salt.count)
        let expected = try unwrap(encryptedVerifierHash, AgileBlockKey.verifierHash)
            .resized(to: parameters.hash.byteCount)
        guard parameters.hash.digest(verifier).matches(expected) else { throw .wrongPassword }
        return try unwrap(encryptedPackageKey, AgileBlockKey.packageKey).resized(to: packageKeyBytes)
    }
}
