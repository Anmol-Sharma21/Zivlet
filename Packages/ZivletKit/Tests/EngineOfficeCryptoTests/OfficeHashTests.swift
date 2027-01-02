import Foundation
import Testing

@testable import EngineOfficeCrypto

/// Bytes from a hexadecimal text.
func hex(_ text: String) -> [UInt8] {
    let digits = Array(text.filter { !$0.isWhitespace })
    return stride(from: 0, to: digits.count, by: 2).compactMap { UInt8(String(digits[$0...($0 + 1)]), radix: 16) }
}

@Suite("Office hashes")
struct OfficeHashTests {
    /// "abc" from FIPS 180-4's examples.
    static let abc: [(OfficeHash, String)] = [
        (.sha1, "a9993e364706816aba3e25717850c26c9cd0d89d"),
        (.sha256, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"),
        (
            .sha384,
            "cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed8086072ba1e7cc2358baeca134c825a7"
        ),
        (
            .sha512,
            "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a"
                + "2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f"
        ),
    ]

    @Test(arguments: abc)
    func theStandardsExampleComesOut(_ hash: OfficeHash, _ digest: String) {
        #expect(hash.digest(Array("abc".utf8)) == hex(digest))
        #expect(hash.byteCount == hex(digest).count)
    }

    @Test func theDescriptorsNames() {
        #expect(["SHA1", "SHA256", "SHA384", "SHA512"].map(OfficeHash.init(rawValue:)) == OfficeHash.allCases)
        #expect(OfficeHash(rawValue: "MD5") == nil)
    }

    /// RFC 4231, test case 2.
    @Test func theRFCsHMACExampleComesOut() {
        let key = SecureBytes(Array("Jefe".utf8))
        let stream = HMACStream(.sha512, key: key)
        Array("what do ya want for nothing?".utf8).withUnsafeBytes { stream.update($0) }
        #expect(
            stream.finish()
                == hex(
                    "164b7a7bfcf819e2e395fbe73b56e0a387bd64222e831fd610270cd7ea250554"
                        + "9758bf75c05a994a6d034f65f8f0e6fdcaeab1a34d4a6b4b636e070a38bce737"))
    }

    @Test(arguments: [1, 4_095, 4_096, 70_000])
    func piecesGiveTheSameHMACAsTheWhole(_ count: Int) {
        let key = SecureBytes(random(64))
        let message = random(count)
        let whole = HMACStream(.sha512, key: key)
        message.withUnsafeBytes { whole.update($0) }
        let pieces = HMACStream(.sha512, key: key)
        for start in stride(from: 0, to: count, by: 1_000) {
            message[start..<min(start + 1_000, count)].withUnsafeBytes { pieces.update($0) }
        }
        #expect(pieces.finish() == whole.finish())
    }

    @Test func digestsCompareWhole() {
        let digest = random(64)
        #expect(constantTimeEqual(digest, digest))
        #expect(!constantTimeEqual(digest, Array(digest.dropLast())))
        for place in [0, 31, 63] {
            var other = digest
            other[place] ^= 1
            #expect(!constantTimeEqual(digest, other))
        }
    }
}

/// Bytes no test can know beforehand.
func random(_ count: Int) -> [UInt8] {
    var generator = SystemRandomNumberGenerator()
    return (0..<count).map { _ in UInt8.random(in: 0...255, using: &generator) }
}

@Suite("Secure bytes")
struct SecureBytesTests {
    @Test func wipingLeavesZeros() {
        let secret = SecureBytes(random(40) + [1])
        #expect(!secret.copy().allSatisfy { $0 == 0 })
        secret.wipe()
        #expect(secret.copy() == [UInt8](repeating: 0, count: 41))
    }

    @Test func noDescriptionShowsTheBytes() {
        let secret = SecureBytes(Array("open sesame".utf8))
        var dumped = ""
        dump(secret, to: &dumped)
        for text in ["\(secret)", String(reflecting: secret), dumped] {
            #expect(!text.contains("sesame") && !text.contains("111") && !text.contains("11"))
        }
    }

    @Test func randomBytesDiffer() throws {
        #expect(try SecureBytes.random(32).copy() != SecureBytes.random(32).copy())
    }

    @Test func aPasswordBecomesUTF16LittleEndian() {
        #expect(SecureBytes(utf16: Array("aé😀".utf8))?.copy() == [0x61, 0, 0xE9, 0, 0x3D, 0xD8, 0x00, 0xDE])
        #expect(SecureBytes(utf16: [0xFF, 0xFE]) == nil)
        #expect(SecureBytes(utf16: [])?.count == 0)
    }
}
