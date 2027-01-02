/// The constants that turn one hash into keys and vectors for different uses ([MS-OFFCRYPTO] 2.3.4.11–2.3.4.14).
enum AgileBlockKey {
    static let verifierInput: [UInt8] = [0xFE, 0xA7, 0xD2, 0x76, 0x3B, 0x4B, 0x9E, 0x79]
    static let verifierHash: [UInt8] = [0xD7, 0xAA, 0x0F, 0x6D, 0x30, 0x61, 0x34, 0x4E]
    static let packageKey: [UInt8] = [0x14, 0x6E, 0x0B, 0xE7, 0xAB, 0xAC, 0xD0, 0xD6]
    static let hmacKey: [UInt8] = [0x5F, 0xB2, 0xAD, 0x01, 0x0C, 0xB9, 0xE1, 0xF6]
    static let hmacValue: [UInt8] = [0xA0, 0x67, 0x7F, 0x02, 0xB2, 0x2C, 0x84, 0x33]
}

/// What fills a key or vector that its hash is too short for.
private let agilePadding: UInt8 = 0x36

/// What a password becomes after the slow hash. Each use takes a key of its own from it.
struct AgilePasswordKey {
    private let hash: OfficeHash
    private let final: SecureBytes

    /// Runs the slow hash. `password` is UTF-16 little-endian without a terminator.
    init(
        password: SecureBytes, salt: [UInt8], hash: OfficeHash, rounds: Int, isCancelled: () -> Bool
    ) throws(OfficeCryptoError) {
        self.hash = hash
        final = try SpinHash.run(password: password, salt: salt, hash: hash, rounds: rounds, isCancelled: isCancelled)
    }

    /// The key for one use: `H(Hn ‖ blockKey)`, cut to `bytes` or padded.
    func key(_ blockKey: [UInt8], bytes: Int) -> SecureBytes {
        let whole = hash.digest(final, then: blockKey)
        defer { whole.wipe() }
        return whole.resized(to: bytes, padding: agilePadding)
    }

    func wipe() { final.wipe() }
}

/// Initialisation vectors ([MS-OFFCRYPTO] 2.3.4.12), always one block long.
enum AgileIV {
    /// `H(salt ‖ blockKey)`, or the salt itself when there is no block key.
    static func make(salt: [UInt8], blockKey: [UInt8] = [], hash: OfficeHash = .sha512) -> [UInt8] {
        let source = blockKey.isEmpty ? salt : hash.digest(salt + blockKey)
        let missing = max(0, AESCipher.blockBytes - source.count)
        return source.prefix(AESCipher.blockBytes) + [UInt8](repeating: agilePadding, count: missing)
    }
}
