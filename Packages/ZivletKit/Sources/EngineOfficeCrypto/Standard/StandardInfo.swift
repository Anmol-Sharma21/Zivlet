/// Office 2007's `EncryptionInfo` ([MS-OFFCRYPTO] 2.3.2, 2.3.3, 2.3.4.5): AES in ECB mode and SHA-1. Zivlet reads it
/// and never writes it. Nothing in it is secret.
struct StandardInfo: Equatable, Sendable {
    let keyBytes: Int
    let salt: [UInt8]
    let encryptedVerifier: [UInt8]
    let encryptedVerifierHash: [UInt8]

    private enum Flag {
        static let cryptoAPI: UInt32 = 0x04
        static let external: UInt32 = 0x10
        static let aes: UInt32 = 0x20
    }

    /// The key size that goes with each AES identifier.
    private static let keyBits: [UInt32: UInt32] = [0x660E: 128, 0x660F: 192, 0x6610: 256]
    private static let sha1: UInt32 = 0x8004
    private static let saltBytes = 16
    private static let hashBytes = 20
    private static let encryptedHashBytes = 32
    /// The header's numbers, before the provider's name.
    private static let fixedHeaderBytes = 32
    private static let longestProviderName = 255
    /// The version, the flags and the header's size.
    private static let prefixBytes = 12

    /// Reads the whole stream, whose version is already known to be x.2.
    init(stream bytes: [UInt8]) throws(OfficeCryptoError) {
        guard let flags = bytes.littleEndian(UInt32.self, at: 4), let size = bytes.littleEndian(UInt32.self, at: 8)
        else { throw .damaged }
        let wanted = Flag.cryptoAPI | Flag.aes
        guard flags & wanted == wanted, flags & Flag.external == 0 else { throw .unsupported }
        guard Int(size) >= Self.fixedHeaderBytes, Int(size) <= bytes.count - Self.prefixBytes else { throw .damaged }

        let end = Self.prefixBytes + Int(size)
        keyBytes = try Self.keyBytes(header: Array(bytes[Self.prefixBytes..<end]))

        let verifier = Array(bytes[end...])
        let hashSizeOffset = 4 + Self.saltBytes + AESCipher.blockBytes
        let hashOffset = hashSizeOffset + 4
        guard verifier.count >= hashOffset + Self.encryptedHashBytes,
            verifier.littleEndian(UInt32.self, at: 0) == UInt32(Self.saltBytes),
            verifier.littleEndian(UInt32.self, at: hashSizeOffset) == UInt32(Self.hashBytes)
        else { throw .damaged }
        salt = Array(verifier[4..<(4 + Self.saltBytes)])
        encryptedVerifier = Array(verifier[(4 + Self.saltBytes)..<hashSizeOffset])
        encryptedVerifierHash = Array(verifier[hashOffset..<(hashOffset + Self.encryptedHashBytes)])
    }

    /// Checks the `EncryptionHeader` and returns the key's size.
    private static func keyBytes(header: [UInt8]) throws(OfficeCryptoError) -> Int {
        guard let algorithm = header.littleEndian(UInt32.self, at: 8), let bits = keyBits[algorithm],
            header.littleEndian(UInt32.self, at: 12) == sha1
        else { throw .unsupported }
        guard header.littleEndian(UInt32.self, at: 16) == bits, isProviderName(Array(header[fixedHeaderBytes...]))
        else { throw .damaged }
        return Int(bits) / 8
    }

    /// UTF-16 with a NUL at its end.
    private static func isProviderName(_ bytes: [UInt8]) -> Bool {
        bytes.count.isMultiple(of: 2) && (2...(longestProviderName + 1) * 2).contains(bytes.count)
            && bytes.suffix(2).allSatisfy { $0 == 0 }
    }
}
