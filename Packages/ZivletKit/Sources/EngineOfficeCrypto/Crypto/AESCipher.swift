import CommonCrypto

/// AES as Office files use it: whole 16-byte blocks without padding, in CBC mode (Agile) or ECB (Standard), with keys
/// of 128, 192 or 256 bits.
enum AESCipher {
    static let blockBytes = kCCBlockSizeAES128
    private static let keySizes = [kCCKeySizeAES128, kCCKeySizeAES192, kCCKeySizeAES256]

    enum Direction: Sendable {
        case encrypt, decrypt

        fileprivate var operation: CCOperation {
            CCOperation(self == .encrypt ? kCCEncrypt : kCCDecrypt)
        }
    }

    /// Works from `input` into `output`, which is at least as long. With no `iv` the mode is ECB.
    static func run(
        _ direction: Direction, key: SecureBytes, iv: [UInt8]?, _ input: UnsafeRawBufferPointer,
        into output: UnsafeMutableRawBufferPointer
    ) throws(OfficeCryptoError) {
        guard input.count.isMultiple(of: blockBytes) else { throw .notWholeBlocks }
        guard keySizes.contains(key.count), iv.map({ $0.count == blockBytes }) ?? true, output.count >= input.count
        else { throw .cipher }
        guard !input.isEmpty else { return }

        let options = CCOptions(iv == nil ? kCCOptionECBMode : 0)
        var moved = 0
        let status = key.withBytes { keyBytes in
            CCCrypt(
                direction.operation, CCAlgorithm(kCCAlgorithmAES), options, keyBytes.baseAddress, keyBytes.count, iv,
                input.baseAddress, input.count, output.baseAddress, output.count, &moved)
        }
        guard status == kCCSuccess, moved == input.count else { throw .cipher }
    }

    static func cbc(
        _ direction: Direction, key: SecureBytes, iv: [UInt8], _ input: [UInt8]
    ) throws(OfficeCryptoError) -> [UInt8] {
        try result(direction, key: key, iv: iv, input).copy()
    }

    static func ecb(_ direction: Direction, key: SecureBytes, _ input: [UInt8]) throws(OfficeCryptoError) -> [UInt8] {
        try result(direction, key: key, iv: nil, input).copy()
    }

    /// Decrypts a wrapped key, or anything else that must stay in wiped memory. With no `iv` the mode is ECB.
    static func unwrap(
        _ cipherText: [UInt8], key: SecureBytes, iv: [UInt8]?
    ) throws(OfficeCryptoError) -> SecureBytes {
        try result(.decrypt, key: key, iv: iv, cipherText)
    }

    /// Encrypts a secret, with zeros after it up to a whole block.
    static func wrap(_ secret: SecureBytes, key: SecureBytes, iv: [UInt8]?) throws(OfficeCryptoError) -> [UInt8] {
        let padded = secret.resized(to: secret.count.rounded(upTo: blockBytes))
        defer { padded.wipe() }
        let output = SecureBytes(count: padded.count)
        try padded.withBytes { (input) throws(OfficeCryptoError) in
            try output.withMutableBytes { (target) throws(OfficeCryptoError) in
                try run(.encrypt, key: key, iv: iv, input, into: target)
            }
        }
        return output.copy()
    }

    private static func result(
        _ direction: Direction, key: SecureBytes, iv: [UInt8]?, _ input: [UInt8]
    ) throws(OfficeCryptoError) -> SecureBytes {
        let output = SecureBytes(count: input.count)
        let source = SecureBytes(input)
        try source.withBytes { (bytes) throws(OfficeCryptoError) in
            try output.withMutableBytes { (target) throws(OfficeCryptoError) in
                try run(direction, key: key, iv: iv, bytes, into: target)
            }
        }
        return output
    }
}
