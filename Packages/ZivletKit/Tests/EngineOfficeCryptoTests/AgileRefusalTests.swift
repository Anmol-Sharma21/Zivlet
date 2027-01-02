import Foundation
import OfficeTestSupport
import Testing

@testable import EngineOfficeCrypto

/// What must not open, and how little is read or written before the refusal.
@Suite("Agile refusals")
struct AgileRefusalTests {
    let package = OOXMLFixtures.docx.package(.small)
    let password = randomPassword()

    @Test func aWrongPasswordIsNoticedBeforeThePackageIsRead() throws {
        let locked = try Agile.lock(package, password, Agile.fast)
        let stream = SpyStream(locked.stream)
        #expect(throws: OfficeCryptoError.wrongPassword) {
            try AgileDecryptor.open(locked.descriptor, stream, password: randomPassword(), isCancelled: { false })
        }
        #expect(stream.counter.bytes == 0)
        // The right password does read it, all of it, so the count above is a real one.
        _ = try AgileDecryptor.open(locked.descriptor, stream, password: password, isCancelled: { false })
        #expect(stream.counter.bytes == locked.stream.count)
        #expect(throws: OfficeCryptoError.wrongPassword) {
            try AgileDecryptor(locked.descriptor, password: SecureBytes([]), isCancelled: { false })
        }
    }

    /// One changed byte anywhere the HMAC covers, its first and last included. Only a stream that passed the check
    /// can be given to `decrypt`, so no plaintext exists at the refusal.
    @Test func aChangedByteBreaksTheIntegrity() throws {
        let locked = try Agile.lock(package, password, Agile.fast)
        for place in [0, 7, 8, 5_000, locked.stream.count - 1] {
            var stream = locked.stream
            stream[place] ^= 1
            #expect(throws: OfficeCryptoError.integrityFailed, "byte \(place)") {
                try Agile.unlock(stream, locked.descriptor, password)
            }
        }
        #expect(throws: OfficeCryptoError.integrityFailed) {
            try Agile.unlock(locked.stream.dropLast(16), locked.descriptor, password)
        }
    }

    @Test func aChangedHMACBreaksTheIntegrity() throws {
        let locked = try Agile.lock(package, password, Agile.fast)
        let integrity = locked.descriptor.integrity
        for changed in [
            AgileIntegrity(encryptedKey: integrity.encryptedKey, encryptedValue: flipped(integrity.encryptedValue)),
            AgileIntegrity(encryptedKey: flipped(integrity.encryptedKey), encryptedValue: integrity.encryptedValue),
        ] {
            let descriptor = AgileDescriptor(
                keyData: locked.descriptor.keyData, integrity: changed, password: locked.descriptor.password)
            #expect(throws: OfficeCryptoError.integrityFailed) {
                try Agile.unlock(locked.stream, descriptor, password)
            }
        }
    }

    private func flipped(_ bytes: [UInt8]) -> [UInt8] { [bytes[0] ^ 1] + bytes.dropFirst() }

    private func resealed(hmacKeyBytes: Int = 64, _ change: (Data) -> Data) throws -> (Data, AgileDescriptor) {
        try Agile.resealed(package, password, hmacKeyBytes: hmacKeyBytes, change)
    }

    private func size(_ value: UInt64, _ stream: Data) -> Data {
        Data([UInt8](littleEndian: value)) + stream.dropFirst(8)
    }

    @Test func aSealedStreamWithAWrongShapeIsDamaged() throws {
        let body = package.count.rounded(upTo: 16)
        let changes: [(Data) -> Data] = [
            { size(UInt64(body) + 1, $0) }, { size(.max, $0) }, { $0.dropLast(1) }, { $0.dropLast(16) },
            { $0.prefix(8) }, { $0.prefix(7) }, { _ in Data() },
        ]
        for (index, change) in changes.enumerated() {
            let (stream, descriptor) = try resealed(change)
            #expect(throws: OfficeCryptoError.damaged, "change \(index)") {
                try Agile.unlock(stream, descriptor, password)
            }
        }
    }

    /// [MS-OFFCRYPTO] 2.3.4.4 lets the stream be larger than its package, by any number of bytes.
    @Test(arguments: [1, 5, 16, 4_099])
    func bytesAfterThePackageAreAllowed(_ count: Int) throws {
        let (stream, descriptor) = try resealed { $0 + Data(random(count)) }
        #expect(try Agile.unlock(stream, descriptor, password) == package)
    }

    /// The same helper with nothing changed: the refusals above are about the shape.
    @Test func aResealedStreamOpens() throws {
        let (stream, descriptor) = try resealed { $0 }
        #expect(try Agile.unlock(stream, descriptor, password) == package)
    }

    /// [MS-OFFCRYPTO] 2.3.4.14 makes the HMAC key as long as the package's salt; we write 64 bytes, as long as the
    /// hash. The zeros that fill a last block change nothing, because HMAC fills a short key with zeros itself.
    @Test(arguments: [16, 20, 32, 64])
    func anHMACKeyOfAnotherLengthOpens(_ count: Int) throws {
        let (stream, sealed) = try resealed(hmacKeyBytes: count) { $0 }
        guard case .agile(let descriptor) = try EncryptionInfoReader.read(EncryptionInfoReader.agileStream(sealed))
        else { return }
        #expect(descriptor.integrity.encryptedKey.count == count.rounded(upTo: 16))
        #expect(try Agile.unlock(stream, descriptor, password) == package)
    }

    @Test func aCancelStopsEveryStep() throws {
        let locked = try Agile.lock(package, password, Agile.fast)
        let decryptor = try AgileDecryptor(locked.descriptor, password: password, isCancelled: { false })
        let checked = try decryptor.checkIntegrity(SpyStream(locked.stream), isCancelled: { false })
        let sink = MemorySink()
        #expect(throws: OfficeCryptoError.cancelled) {
            try decryptor.decrypt(checked, into: sink, isCancelled: { true })
        }
        #expect(sink.bytes.isEmpty)
        #expect(throws: OfficeCryptoError.cancelled) {
            try decryptor.checkIntegrity(SpyStream(locked.stream), isCancelled: { true })
        }
        #expect(throws: OfficeCryptoError.cancelled) {
            try AgileEncryptor.encrypt(
                MappedInput(bytes: package), password: password, parameters: Agile.fast, into: sink,
                isCancelled: { true })
        }
        #expect(sink.bytes.isEmpty)
    }

    /// The encryptor is told the size first, so a source of another size is noticed.
    @Test func aSourceOfAnotherSizeIsRefused() throws {
        let encryptor = try AgileEncryptor(
            packageBytes: 100, password: password, parameters: Agile.fast, sink: MemorySink(), isCancelled: { false })
        try encryptor.writeAll(Data(count: 99))
        #expect(throws: OfficeCryptoError.damaged) { try encryptor.finish() }
        #expect(throws: OfficeCryptoError.damaged) { try encryptor.writeAll(Data(count: 2)) }
    }
}
