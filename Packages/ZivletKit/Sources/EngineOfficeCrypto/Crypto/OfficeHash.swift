import CommonCrypto
import Foundation

/// The hashes an Office file may name, by the names its descriptor uses.
enum OfficeHash: String, Sendable, CaseIterable {
    case sha1 = "SHA1"
    case sha256 = "SHA256"
    case sha384 = "SHA384"
    case sha512 = "SHA512"

    /// A hash by the name in a file. [MS-OFFCRYPTO] 2.3.4.10 writes SHA-1 with a hyphen; both are taken.
    init?(descriptorName name: String) { self.init(rawValue: name == "SHA-1" ? "SHA1" : name) }

    var byteCount: Int {
        switch self {
        case .sha1: Int(CC_SHA1_DIGEST_LENGTH)
        case .sha256: Int(CC_SHA256_DIGEST_LENGTH)
        case .sha384: Int(CC_SHA384_DIGEST_LENGTH)
        case .sha512: Int(CC_SHA512_DIGEST_LENGTH)
        }
    }

    fileprivate var hmacAlgorithm: CCHmacAlgorithm {
        switch self {
        case .sha1: CCHmacAlgorithm(kCCHmacAlgSHA1)
        case .sha256: CCHmacAlgorithm(kCCHmacAlgSHA256)
        case .sha384: CCHmacAlgorithm(kCCHmacAlgSHA384)
        case .sha512: CCHmacAlgorithm(kCCHmacAlgSHA512)
        }
    }

    /// Writes the digest of `bytes` to `target`, which has room for `byteCount` bytes and does not overlap them.
    func digest(_ bytes: UnsafeRawBufferPointer, into target: UnsafeMutablePointer<UInt8>) {
        let length = CC_LONG(bytes.count)
        switch self {
        case .sha1: CC_SHA1(bytes.baseAddress, length, target)
        case .sha256: CC_SHA256(bytes.baseAddress, length, target)
        case .sha384: CC_SHA384(bytes.baseAddress, length, target)
        case .sha512: CC_SHA512(bytes.baseAddress, length, target)
        }
    }

    func digest(_ bytes: [UInt8]) -> [UInt8] {
        [UInt8](unsafeUninitializedCapacity: byteCount) { target, count in
            bytes.withUnsafeBytes { raw in target.baseAddress.map { digest(raw, into: $0) } }
            count = byteCount
        }
    }

    /// The digest of a secret, with more bytes after it, as a secret of its own.
    func digest(_ secret: SecureBytes, then suffix: [UInt8] = []) -> SecureBytes {
        let message = SecureBytes(count: secret.count + suffix.count)
        message.withMutableBytes { target in
            secret.withBytes { target.copyMemory(from: $0) }
            UnsafeMutableRawBufferPointer(rebasing: target[secret.count...]).copyBytes(from: suffix)
        }
        defer { message.wipe() }
        let result = SecureBytes(count: byteCount)
        result.withMutableBytes { target in
            guard let base = target.assumingMemoryBound(to: UInt8.self).baseAddress else { return }
            message.withBytes { digest($0, into: base) }
        }
        return result
    }
}

/// An HMAC over bytes that come in pieces.
final class HMACStream {
    private let context = UnsafeMutablePointer<CCHmacContext>.allocate(capacity: 1)
    private let hash: OfficeHash

    init(_ hash: OfficeHash, key: SecureBytes) {
        self.hash = hash
        context.initialize(to: CCHmacContext())
        key.withBytes { CCHmacInit(context, hash.hmacAlgorithm, $0.baseAddress, $0.count) }
    }

    /// The context holds the key's pads, so it is wiped like a key.
    deinit {
        _ = memset_s(context, MemoryLayout<CCHmacContext>.size, 0, MemoryLayout<CCHmacContext>.size)
        context.deallocate()
    }

    func update(_ bytes: UnsafeRawBufferPointer) { CCHmacUpdate(context, bytes.baseAddress, bytes.count) }

    /// The value over everything so far; call it once, at the end.
    func finish() -> [UInt8] {
        [UInt8](unsafeUninitializedCapacity: hash.byteCount) { target, count in
            CCHmacFinal(context, target.baseAddress)
            count = hash.byteCount
        }
    }
}
