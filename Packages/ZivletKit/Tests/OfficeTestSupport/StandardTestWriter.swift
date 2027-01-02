import CommonCrypto
import CryptoKit
import Foundation

/// Writes Office 2007's Standard encryption for the tests only: the product never writes it.
/// Hashing is CryptoKit's and no code is shared with the engine, but both come from one reading of [MS-OFFCRYPTO]
/// 2.3.4.5–2.3.4.9.
public struct StandardTestWriter: Sendable {
    public var version: [UInt8] = [3, 0, 2, 0]
    /// CryptoAPI and AES.
    public var flags: UInt32 = 0x24
    public var algorithm: UInt32
    public var hashAlgorithm: UInt32 = 0x8004
    public var keyBits: UInt32
    /// Replaces the header's true size.
    public var headerBytes: UInt32?
    public var providerName = "Microsoft Enhanced RSA and AES Cryptographic Provider\0"

    private let realKeyBytes: Int

    /// `keyBits` is 128, 192 or 256.
    public init(keyBits: Int) {
        self.keyBits = UInt32(keyBits)
        realKeyBytes = keyBits / 8
        algorithm = [128: 0x660E, 192: 0x660F, 256: 0x6610][keyBits] ?? 0
    }

    /// The `EncryptionInfo` and `EncryptedPackage` streams. `password` is UTF-16 little-endian.
    public func streams(package: Data, password: [UInt8]) -> (info: [UInt8], package: Data) {
        let salt = Self.random(16)
        let verifier = Self.random(16)
        let key = self.key(password: password, salt: salt)
        let verifierHash = Array(Insecure.SHA1.hash(data: verifier)) + [UInt8](repeating: 0, count: 12)

        let name = providerName.utf16.flatMap { Self.bytes($0) }
        let fields: [UInt32] = [flags, 0, algorithm, hashAlgorithm, keyBits, 0x18, 0, 0]
        let header = fields.flatMap { Self.bytes($0) } + name
        var info = version + Self.bytes(flags) + Self.bytes(headerBytes ?? UInt32(header.count)) + header
        info += Self.bytes(16 as UInt32) + salt + Self.ecb(key, verifier)
        info += Self.bytes(20 as UInt32) + Self.ecb(key, verifierHash)

        let padding = (16 - package.count % 16) % 16
        let body = Self.ecb(key, [UInt8](package) + [UInt8](repeating: 0, count: padding))
        return (info, Data(Self.bytes(UInt64(package.count)) + body))
    }

    private func key(password: [UInt8], salt: [UInt8]) -> [UInt8] {
        var hash = Array(Insecure.SHA1.hash(data: salt + password))
        for round in 0..<50_000 { hash = Array(Insecure.SHA1.hash(data: Self.bytes(UInt32(round)) + hash)) }
        hash = Array(Insecure.SHA1.hash(data: hash + [0, 0, 0, 0]))
        func half(_ fill: UInt8) -> [UInt8] {
            let block = (0..<64).map { $0 < hash.count ? hash[$0] ^ fill : fill }
            return Array(Insecure.SHA1.hash(data: block))
        }
        return Array((half(0x36) + half(0x5C)).prefix(realKeyBytes))
    }

    private static func bytes<Value: FixedWidthInteger>(_ value: Value) -> [UInt8] {
        withUnsafeBytes(of: value.littleEndian, Array.init)
    }

    private static func random(_ count: Int) -> [UInt8] { (0..<count).map { _ in UInt8.random(in: 0...255) } }

    private static func ecb(_ key: [UInt8], _ plain: [UInt8]) -> [UInt8] {
        var output = [UInt8](repeating: 0, count: plain.count)
        var moved = 0
        let status = CCCrypt(
            CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode), key, key.count, nil,
            plain, plain.count, &output, output.count, &moved)
        return status == kCCSuccess ? output : []
    }
}
