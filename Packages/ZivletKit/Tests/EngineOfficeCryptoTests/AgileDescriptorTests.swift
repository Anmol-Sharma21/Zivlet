import Foundation
import Testing

@testable import EngineOfficeCrypto

/// The `EncryptionInfo` stream of Agile encryption ([MS-OFFCRYPTO] 2.3.4.10): what we write reads back, and what we
/// do not read is refused by class.
@Suite("Agile descriptor")
struct AgileDescriptorTests {
    static func descriptor(spins: Int = 100_000) -> AgileDescriptor {
        AgileDescriptor(
            keyData: AgileParameters(salt: random(16), keyBits: 256, hash: .sha512),
            integrity: AgileIntegrity(encryptedKey: random(64), encryptedValue: random(64)),
            password: AgilePasswordEncryptor(
                spinCount: spins, parameters: AgileParameters(salt: random(16), keyBits: 256, hash: .sha512),
                encryptedVerifierInput: random(16), encryptedVerifierHash: random(64), encryptedPackageKey: random(32)))
    }

    static func xml(_ descriptor: AgileDescriptor = descriptor()) -> String {
        String(decoding: AgileDescriptorXML.encode(descriptor), as: UTF8.self)
    }

    static func stream(_ xml: String, version: [UInt8] = [4, 0, 4, 0, 0x40, 0, 0, 0]) -> [UInt8] {
        version + Array(xml.utf8)
    }

    static func read(_ bytes: [UInt8]) -> Result<EncryptionInfo, OfficeCryptoError> {
        Result { () throws(OfficeCryptoError) in try EncryptionInfoReader.read(bytes) }
    }

    @Test func whatWeWriteReadsBack() {
        let descriptor = Self.descriptor()
        let stream = EncryptionInfoReader.agileStream(descriptor)
        #expect(Array(stream.prefix(8)) == [4, 0, 4, 0, 0x40, 0, 0, 0])
        #expect(Self.read(stream) == .success(.agile(descriptor)))
    }

    @Test func otherHashesAndKeySizesReadBack() {
        for (hash, bits) in [(OfficeHash.sha1, 128), (.sha256, 192), (.sha384, 256)] {
            let parameters = AgileParameters(salt: random(20), keyBits: bits, hash: hash)
            let whole = hash.byteCount.rounded(upTo: 16)
            let descriptor = AgileDescriptor(
                keyData: parameters,
                integrity: AgileIntegrity(encryptedKey: random(whole), encryptedValue: random(whole)),
                password: AgilePasswordEncryptor(
                    spinCount: 50_000, parameters: parameters, encryptedVerifierInput: random(32),
                    encryptedVerifierHash: random(whole), encryptedPackageKey: random(32)))
            #expect(Self.read(Self.stream(Self.xml(descriptor))) == .success(.agile(descriptor)))
        }
    }

    @Test func theXMLSaysWhatOfficeExpects() {
        let xml = Self.xml()
        #expect(xml.hasPrefix(#"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>"#))
        for text in [
            #"xmlns="http://schemas.microsoft.com/office/2006/encryption""#,
            #"xmlns:p="http://schemas.microsoft.com/office/2006/keyEncryptor/password""#,
            #"<keyEncryptor uri="http://schemas.microsoft.com/office/2006/keyEncryptor/password">"#,
            #"spinCount="100000""#, #"saltSize="16""#, #"blockSize="16""#, #"keyBits="256""#, #"hashSize="64""#,
            #"cipherAlgorithm="AES""#, #"cipherChaining="ChainingModeCBC""#, #"hashAlgorithm="SHA512""#,
        ] {
            #expect(xml.contains(text), "\(text)")
        }
        // The certificate namespace is declared, as Office does; no certificate may open the file.
        #expect(!xml.contains(#"uri="http://schemas.microsoft.com/office/2006/keyEncryptor/certificate""#))
        #expect(!xml.contains("<c:"))
        #expect(xml.components(separatedBy: "<keyEncryptor ").count == 2)
    }

    /// One text in our own XML replaced by another, and the error that must follow.
    struct Change: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let old: String
        let new: String
        let error: OfficeCryptoError

        init(_ name: String, _ old: String, _ new: String, _ error: OfficeCryptoError) {
            (testDescription, self.old, self.new, self.error) = (name, old, new, error)
        }
    }

    static let changes: [Change] = [
        Change("DOCTYPE", "<encryption ", "<!DOCTYPE encryption><encryption ", .damaged),
        Change("doctype", "<encryption ", "<!doctype encryption><encryption ", .damaged),
        Change("ENTITY", "<encryption ", #"<!ENTITY a "b"><encryption "#, .damaged),
        Change("another encoding", "UTF-8", "UTF-7", .damaged),
        Change("no keyData", "<keyData ", "<other ", .damaged),
        Change("two keyData", "<dataIntegrity ", "<keyData/><dataIntegrity ", .damaged),
        Change("no dataIntegrity", "<dataIntegrity ", "<other ", .damaged),
        Change("no password encryptor", "<p:encryptedKey ", "<p:other ", .damaged),
        Change("certificate only", "<p:encryptedKey ", "<c:encryptedKey ", .certificateOnly),
        Change("DES", #"cipherAlgorithm="AES""#, #"cipherAlgorithm="DES""#, .unsupported),
        Change("RC4", #"cipherAlgorithm="AES""#, #"cipherAlgorithm="RC4""#, .unsupported),
        Change("CFB chaining", "ChainingModeCBC", "ChainingModeCFB", .unsupported),
        Change("MD5", #"hashAlgorithm="SHA512""#, #"hashAlgorithm="MD5""#, .unsupported),
        Change("a hash size not the hash's", #"hashSize="64""#, #"hashSize="32""#, .damaged),
        Change("512-bit key", #"keyBits="256""#, #"keyBits="512""#, .unsupported),
        Change("8-byte blocks", #"blockSize="16""#, #"blockSize="8""#, .damaged),
        Change("10,000,001 rounds", #"spinCount="100000""#, #"spinCount="10000001""#, .unsupported),
        Change("rounds below zero", #"spinCount="100000""#, #"spinCount="-1""#, .damaged),
        Change("no round count", "spinCount=", "count=", .damaged),
        Change("a salt size not the salt's", #"saltSize="16""#, #"saltSize="8""#, .damaged),
        Change("bad base64", #"saltValue=""#, #"saltValue="*"#, .damaged),
        Change("unclosed", "</encryption>", "", .damaged),
        Change("no HMAC key", "encryptedHmacKey=\"", "encryptedHmacKey=\"\" other=\"", .damaged),
        Change("another root", "encryption", "encryptions", .damaged),
    ]

    @Test(arguments: changes)
    func aChangedDescriptorIsRefused(_ change: Change) {
        let old = Self.xml()
        let xml = old.replacing(change.old, with: change.new)
        #expect(xml != old)
        #expect(Self.read(Self.stream(xml)) == .failure(change.error))
    }

    /// A salt or cipher text of a length that cannot be.
    @Test func sizesOutOfRangeAreRefused() {
        let sound = Self.descriptor()
        func refused(_ error: OfficeCryptoError, salt: Int? = nil, verifier: Int? = nil, key: Int? = nil) {
            let password = AgilePasswordEncryptor(
                spinCount: 1,
                parameters: AgileParameters(salt: random(salt ?? 16), keyBits: 256, hash: .sha512),
                encryptedVerifierInput: random(salt == 64 ? 64 : 16), encryptedVerifierHash: random(verifier ?? 64),
                encryptedPackageKey: random(key ?? 32))
            let xml = Self.xml(
                AgileDescriptor(keyData: sound.keyData, integrity: sound.integrity, password: password))
            #expect(Self.read(Self.stream(xml)) == .failure(error))
        }
        refused(.damaged, salt: 0)
        refused(.damaged, salt: 65)
        refused(.damaged, verifier: 63)
        refused(.damaged, verifier: 48)
        refused(.damaged, key: 31)
        refused(.damaged, key: 16)
    }

    @Test func theMostRoundsAreRead() {
        let descriptor = Self.descriptor(spins: OfficeLimits.maximumSpins)
        #expect(Self.read(Self.stream(Self.xml(descriptor))) == .success(.agile(descriptor)))
    }

    /// UTF-16 would hide a DOCTYPE from a search for its bytes.
    @Test func utf16IsRefused() {
        let wide = Self.xml().utf16.flatMap { [UInt8](littleEndian: $0) }
        #expect(Self.read([4, 0, 4, 0, 0x40, 0, 0, 0] + wide) == .failure(.damaged))
        #expect(Self.read([4, 0, 4, 0, 0x40, 0, 0, 0, 0xFF, 0xFE] + wide) == .failure(.damaged))
    }

    @Test func aStreamOver64KBIsRefused() {
        let xml = Self.xml()
        let sized = { (count: Int) in
            Self.stream(xml + String(repeating: " ", count: count - 8 - xml.utf8.count))
        }
        #expect(throws: Never.self) { try Self.read(sized(65_536)).get() }
        #expect(Self.read(sized(65_537)) == .failure(.damaged))
    }

    /// The first eight bytes choose the kind of encryption ([MS-OFFCRYPTO] 2.3.4.5–2.3.4.10).
    @Test func theVersionChoosesTheKind() {
        let xml = Self.xml()
        func kind(_ version: [UInt8]) -> Result<EncryptionInfo, OfficeCryptoError> {
            Self.read(Self.stream(xml, version: version))
        }
        for major in [2, 3, 4] as [UInt8] {
            // Read as Standard, for which the XML is no header; StandardReadTests has sound ones.
            #expect(kind([major, 0, 2, 0, 0x24, 0, 0, 0]) == .failure(.damaged))
        }
        for major in [3, 4] as [UInt8] {
            #expect(kind([major, 0, 3, 0, 0x10, 0, 0, 0]) == .failure(.unsupported))
        }
        #expect(kind([1, 0, 1, 0, 0, 0, 0, 0]) == .failure(.unsupported))
        #expect(kind([4, 0, 4, 0, 0x24, 0, 0, 0]) == .failure(.damaged))
        #expect(Self.read([4, 0, 4, 0, 0x40, 0, 0]) == .failure(.damaged))
        #expect(Self.read([]) == .failure(.damaged))
    }

    /// [MS-OFFCRYPTO] 2.3.4.10 spells it with a hyphen; both spellings are taken.
    @Test func bothSpellingsOfSHA1AreRead() throws {
        func hash(_ name: String) throws -> OfficeHash? {
            let weak = Self.xml()
                .replacing("hashAlgorithm=\"SHA512\"", with: "hashAlgorithm=\"\(name)\"")
                .replacing("hashSize=\"64\"", with: "hashSize=\"20\"")
            guard case .agile(let found) = try EncryptionInfoReader.read(Self.stream(weak)) else { return nil }
            return found.keyData.hash
        }
        #expect(try hash("SHA1") == .sha1)
        #expect(try hash("SHA-1") == .sha1)
        #expect(throws: OfficeCryptoError.unsupported) { try hash("SHA-512") }
    }
}
