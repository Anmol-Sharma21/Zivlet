import Testing

@testable import EngineOfficeCrypto

/// The CBC-AES256 example of NIST SP 800-38A (F.2.5, F.2.6) and the refusals.
@Suite("AES for Office files")
struct AESCipherTests {
    static let key = hex("603deb1015ca71be2b73aef0857d77811f352c073b6108d72d9810a30914dff4")
    static let iv = hex("000102030405060708090a0b0c0d0e0f")
    static let plain = hex(
        "6bc1bee22e409f96e93d7e117393172aae2d8a571e03ac9c9eb76fac45af8e51"
            + "30c81c46a35ce411e5fbc1191a0a52eff69f2445df4f9b17ad2b417be66c3710")
    static let cipherText = hex(
        "f58c4c04d6e5f1ba779eabfb5f7bfbd69cfc4e967edb808d679f777bc6702c7d"
            + "39f23369a9d9bacfa530e26304231461b2eb05e2c39be9fcda6c19078c6a9d1b")

    @Test func theStandardsExampleEncryptsAndDecrypts() throws {
        let key = SecureBytes(Self.key)
        #expect(try AESCipher.cbc(.encrypt, key: key, iv: Self.iv, Self.plain) == Self.cipherText)
        #expect(try AESCipher.cbc(.decrypt, key: key, iv: Self.iv, Self.cipherText) == Self.plain)
    }

    /// F.1.1 and F.1.5: one block in ECB mode.
    @Test func oneBlockInECB() throws {
        let block = Array(Self.plain.prefix(16))
        let short = SecureBytes(hex("2b7e151628aed2a6abf7158809cf4f3c"))
        #expect(try AESCipher.ecb(.encrypt, key: short, block) == hex("3ad77bb40d7a3660a89ecaf32466ef97"))
        let long = SecureBytes(Self.key)
        #expect(try AESCipher.ecb(.encrypt, key: long, block) == hex("f3eed1bdb5d2a03c064b5a7e3db181f8"))
        #expect(try AESCipher.ecb(.decrypt, key: long, hex("f3eed1bdb5d2a03c064b5a7e3db181f8")) == block)
    }

    @Test(arguments: [1, 15, 17])
    func aPartOfABlockIsRefused(_ count: Int) {
        let key = SecureBytes(Self.key)
        #expect(throws: OfficeCryptoError.notWholeBlocks) {
            try AESCipher.cbc(.encrypt, key: key, iv: Self.iv, random(count))
        }
    }

    @Test func aKeyOrIVOfAnotherSizeIsRefused() {
        let block = random(16)
        #expect(throws: OfficeCryptoError.cipher) { try AESCipher.ecb(.encrypt, key: SecureBytes(random(20)), block) }
        #expect(throws: OfficeCryptoError.cipher) {
            try AESCipher.cbc(.encrypt, key: SecureBytes(Self.key), iv: random(15), block)
        }
    }

    @Test func nothingBecomesNothing() throws {
        #expect(try AESCipher.cbc(.decrypt, key: SecureBytes(Self.key), iv: Self.iv, []) == [])
    }
}
