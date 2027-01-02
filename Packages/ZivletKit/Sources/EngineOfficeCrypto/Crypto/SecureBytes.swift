import Foundation
import Security

/// A key, a password or anything a key can be worked out from. The bytes live in one allocation of their
/// own, which `wipe()` and `deinit` overwrite with zeros through `memset_s` (the compiler may not drop it). No
/// description shows them. Best effort: CommonCrypto's own key schedules are out of reach.
///
/// Not `Sendable`: one job's step makes it, uses it and lets it go.
final class SecureBytes {
    let count: Int
    /// One byte at least, so there is always an address.
    private let allocation: UnsafeMutableRawBufferPointer

    /// Told +1 when a buffer is made and -1 when it was zeroed and freed, for the test that none outlives its step.
    @TaskLocal static var observer: (@Sendable (Int) -> Void)?

    /// Zeros, to be filled through `withMutableBytes`.
    init(count: Int) {
        self.count = count
        allocation = .allocate(byteCount: max(1, count), alignment: 16)
        allocation.initializeMemory(as: UInt8.self, repeating: 0)
        Self.observer?(1)
    }

    convenience init(_ bytes: [UInt8]) {
        self.init(count: bytes.count)
        allocation.copyBytes(from: bytes)
    }

    /// A password's UTF-8 bytes as UTF-16 little-endian, the form Office hashes; nil when they are not UTF-8. The
    /// text never becomes a `String`, whose bytes could not be wiped.
    convenience init?<Bytes: Sequence>(utf16 utf8: Bytes) where Bytes.Element == UInt8 {
        var units = 0
        let isBroken = transcode(
            utf8.makeIterator(), from: UTF8.self, to: UTF16.self, stoppingOnError: true, into: { _ in units += 1 })
        guard !isBroken else { return nil }
        self.init(count: units * 2)
        var offset = 0
        _ = transcode(utf8.makeIterator(), from: UTF8.self, to: UTF16.self, stoppingOnError: true) { unit in
            allocation.storeBytes(of: unit.littleEndian, toByteOffset: offset, as: UInt16.self)
            offset += 2
        }
    }

    deinit {
        zero()
        allocation.deallocate()
        Self.observer?(-1)
    }

    /// Bytes from the system's generator.
    static func random(_ count: Int) throws(OfficeCryptoError) -> SecureBytes {
        let bytes = SecureBytes(count: count)
        let status = bytes.withMutableBytes { raw in
            raw.baseAddress.map { SecRandomCopyBytes(kSecRandomDefault, raw.count, $0) } ?? errSecSuccess
        }
        guard status == errSecSuccess else { throw .noRandomBytes }
        return bytes
    }

    /// Overwrites the bytes with zeros in place; they read as zeros from then on.
    func wipe() { zero() }

    private func zero() {
        guard let base = allocation.baseAddress else { return }
        _ = memset_s(base, allocation.count, 0, allocation.count)
    }

    func withBytes<Result, Failure: Error>(
        _ body: (UnsafeRawBufferPointer) throws(Failure) -> Result
    ) throws(Failure) -> Result {
        try body(UnsafeRawBufferPointer(rebasing: allocation[0..<count]))
    }

    func withMutableBytes<Result, Failure: Error>(
        _ body: (UnsafeMutableRawBufferPointer) throws(Failure) -> Result
    ) throws(Failure) -> Result {
        try body(UnsafeMutableRawBufferPointer(rebasing: allocation[0..<count]))
    }

    /// The first `length` bytes as a secret of their own, `padding` after them when there are fewer.
    func resized(to length: Int, padding: UInt8 = 0) -> SecureBytes {
        let result = SecureBytes(count: length)
        result.withMutableBytes { target in
            _ = target.initializeMemory(as: UInt8.self, repeating: padding)
            target.copyMemory(from: UnsafeRawBufferPointer(rebasing: allocation[0..<min(count, length)]))
        }
        return result
    }

    /// The bytes in an ordinary array, which nobody wipes: for what is no secret, and for the tests.
    func copy() -> [UInt8] { withBytes { [UInt8]($0) } }
}

extension SecureBytes: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String { "<secret>" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: [], displayStyle: .class) }
}

extension SecureBytes {
    /// Whether the bytes are the same, in a time that does not depend on where they differ.
    func matches(_ other: SecureBytes) -> Bool {
        guard count == other.count else { return false }
        return withBytes { one in
            other.withBytes { two in
                guard let left = one.baseAddress, let right = two.baseAddress else { return true }
                return timingsafe_bcmp(left, right, one.count) == 0
            }
        }
    }
}

/// Whether two digests are equal, in a time that does not depend on where they differ.
func constantTimeEqual(_ lhs: [UInt8], _ rhs: [UInt8]) -> Bool {
    lhs.count == rhs.count && timingsafe_bcmp(lhs, rhs, lhs.count) == 0
}
