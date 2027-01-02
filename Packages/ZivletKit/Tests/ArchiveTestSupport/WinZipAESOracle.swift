import CommonCrypto
import Foundation

/// WinZip's AES encryption of ZIP entries (AE-1 and AE-2), read with Apple's CommonCrypto from the public
/// specification: an opinion on what Zivlet writes that shares no code with libarchive.
public enum WinZipAESOracle {
    public struct Refused: Error, Equatable {
        public enum Reason: Sendable { case notAES, wrongPassword, badCode, badData }
        public let reason: Reason

        public init(reason: Reason) { self.reason = reason }
    }

    /// The entry's extra field 0x9901.
    public struct Field: Equatable, Sendable {
        /// 1 keeps the CRC-32 of the contents, 2 leaves it zero.
        public let version: Int
        /// 3 is AES-256.
        public let strength: Int
        /// 0 stored, 8 deflated.
        public let method: Int

        public init?(_ entry: ZipDirectory.Entry) {
            guard let bytes = entry.extras[fieldID].map(Array.init), bytes.count == 7, bytes[2...3] == [0x41, 0x45]
            else { return nil }
            version = Int(bytes[0]) | Int(bytes[1]) << 8
            strength = Int(bytes[4])
            method = Int(bytes[5]) | Int(bytes[6]) << 8
        }
    }

    private static let fieldID = 0x9901
    private static let aes256 = 3
    private static let (saltBytes, keyBytes, verifierBytes, codeBytes) = (16, 32, 2, 10)
    private static let rounds: UInt32 = 1000

    /// The entry's contents. Checks the verifier, the authentication code, the size and, for AE-1, the CRC-32.
    public static func decrypt(_ entry: ZipDirectory.Entry, in zip: ZipDirectory, password: String) throws -> Data {
        guard entry.method == 99, let field = Field(entry), field.strength == aes256 else {
            throw Refused(reason: .notAES)
        }
        let bytes = [UInt8](zip.file[entry.payload])
        guard bytes.count >= saltBytes + verifierBytes + codeBytes else { throw Refused(reason: .badData) }
        let keys = derive(Array(password.utf8), salt: Array(bytes[..<saltBytes]))
        let start = saltBytes + verifierBytes
        guard Array(bytes[saltBytes..<start]) == Array(keys[(2 * keyBytes)...]) else {
            throw Refused(reason: .wrongPassword)
        }
        let body = Array(bytes[start..<bytes.count - codeBytes])
        guard code(of: body, key: Array(keys[keyBytes..<2 * keyBytes])) == Array(bytes.suffix(codeBytes)) else {
            throw Refused(reason: .badCode)
        }
        let packed = Data(counterMode(body, key: Array(keys[..<keyBytes])))
        let data = field.method == 8 ? try (packed as NSData).decompressed(using: .zlib) as Data : packed
        let crc = field.version == 1 ? Checksum.crc32(data) : 0
        guard data.count == entry.size, entry.crc == crc else { throw Refused(reason: .badData) }
        return data
    }

    private static func derive(_ password: [UInt8], salt: [UInt8]) -> [UInt8] {
        var keys = [UInt8](repeating: 0, count: 2 * keyBytes + verifierBytes)
        let status = password.withUnsafeBytes { text in
            CCKeyDerivationPBKDF(
                CCPBKDFAlgorithm(kCCPBKDF2), text.bindMemory(to: CChar.self).baseAddress, password.count, salt,
                salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), rounds, &keys, keys.count)
        }
        precondition(status == kCCSuccess)
        return keys
    }

    private static func code(of body: [UInt8], key: [UInt8]) -> [UInt8] {
        var mac = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
        CCHmac(CCHmacAlgorithm(kCCHmacAlgSHA1), key, key.count, body, body.count, &mac)
        return Array(mac[..<codeBytes])
    }

    /// WinZip counts from 1, lowest byte first, which CommonCrypto's own counter mode does not do.
    private static func counterMode(_ body: [UInt8], key: [UInt8]) -> [UInt8] {
        let block = kCCBlockSizeAES128
        let blocks = (body.count + block - 1) / block
        var counters = [UInt8](repeating: 0, count: blocks * block)
        for index in 0..<blocks {
            for byte in 0..<8 { counters[index * block + byte] = UInt8(truncatingIfNeeded: (index + 1) >> (8 * byte)) }
        }
        var stream = [UInt8](repeating: 0, count: counters.count)
        var written = 0
        let status = CCCrypt(
            CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode), key, key.count, nil,
            counters, counters.count, &stream, stream.count, &written)
        precondition(status == kCCSuccess && written == stream.count)
        return zip(body, stream).map { $0 ^ $1 }
    }
}

/// The start of a ZipCrypto entry (APPNOTE 6.1): whether a password gets past its one-byte check.
public enum ZipCryptoOracle {
    public static func passesCheck(_ password: String, _ entry: ZipDirectory.Entry, in zip: ZipDirectory) -> Bool {
        var keys: (UInt32, UInt32, UInt32) = (0x1234_5678, 0x2345_6789, 0x3456_7890)
        func step(_ crc: UInt32, _ byte: UInt8) -> UInt32 {
            (0..<8).reduce(crc ^ UInt32(byte)) { value, _ in
                value & 1 == 1 ? 0xEDB8_8320 ^ value >> 1 : value >> 1
            }
        }
        func update(_ byte: UInt8) {
            keys.0 = step(keys.0, byte)
            keys.1 = (keys.1 &+ (keys.0 & 0xFF)) &* 134_775_813 &+ 1
            keys.2 = step(keys.2, UInt8(keys.1 >> 24))
        }
        for byte in password.utf8 { update(byte) }
        var last: UInt8 = 0
        for byte in zip.file[entry.payload].prefix(12) {
            let value = UInt16(truncatingIfNeeded: keys.2) | 2
            last = byte ^ UInt8(truncatingIfNeeded: (value &* (value ^ 1)) >> 8)
            update(last)
        }
        // A size that came after the data leaves only the time to check against.
        return Int(last) == (entry.flags & 8 != 0 ? entry.time >> 8 : entry.crc >> 24)
    }
}
