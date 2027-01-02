import Foundation
import OfficeTestSupport
import TestSupport
import Testing

@testable import EngineOfficeCrypto

/// Office 2007's Standard encryption, read only. This is circular: the test writer and the reader come from one
/// reading of [MS-OFFCRYPTO], so a mistake in that reading would pass here. No file made by Office was at hand.
@Suite("Standard encryption")
struct StandardReadTests {
    let package = OOXMLFixtures.docx.package(.small)
    let password = randomPassword()

    private func unlock(_ streams: (info: [UInt8], package: Data), _ password: SecureBytes) throws -> Data {
        guard case .standard(let info) = try EncryptionInfoReader.read(streams.info) else { return Data() }
        let sink = MemorySink()
        let decryptor = try StandardDecryptor(info, password: password, isCancelled: { false })
        try decryptor.decrypt(SpyStream(streams.package), into: sink, isCancelled: { false })
        return sink.bytes
    }

    @Test(arguments: [128, 192, 256])
    func everyKeySizeOpens(_ keyBits: Int) throws {
        let streams = StandardTestWriter(keyBits: keyBits).streams(package: package, password: password.copy())
        #expect(try unlock(streams, password) == package)
        #expect(throws: OfficeCryptoError.wrongPassword) { try unlock(streams, randomPassword()) }
    }

    @Test(arguments: [2, 3, 4] as [UInt8])
    func everyVersionOpensAndTheProbeSaysStandard(_ major: UInt8) throws {
        var writer = StandardTestWriter(keyBits: 128)
        writer.version = [major, 0, 2, 0]
        let streams = writer.streams(package: package, password: password.copy())
        #expect(try unlock(streams, password) == package)

        let dir = try TempDir()
        let url = try TestContainer.write("Legacy.docx", in: dir) { output in
            let container = CFBWriter(output: output, version: .v3)
            try container.writeAll(streams.package)
            try container.finish(root: [
                .largeStream(try CFBName("EncryptedPackage")), .stream(try CFBName("EncryptionInfo"), streams.info),
            ])
        }
        #expect(OfficeProbe.classify(url) == .standard)
        let reader = try CFBReader(mapping: url)
        var stream = try reader.largeStream(at: ["EncryptedPackage"])
        let stored = (info: try reader.smallStream(at: ["EncryptionInfo"]), package: stream.readAll())
        #expect(try unlock(stored, password) == package)
    }

    private func refused(_ error: OfficeCryptoError, _ change: (inout StandardTestWriter) -> Void) {
        var writer = StandardTestWriter(keyBits: 128)
        change(&writer)
        let info = writer.streams(package: Data(count: 16), password: []).info
        #expect(throws: error) { try EncryptionInfoReader.read(info) }
    }

    @Test func otherAlgorithmsAreUnsupported() {
        refused(.unsupported) { $0.flags = 0x04 }
        refused(.unsupported) { $0.flags = 0x20 }
        refused(.unsupported) { $0.flags = 0x34 }
        refused(.unsupported) { $0.algorithm = 0x6801 }
        refused(.unsupported) { $0.hashAlgorithm = 0x8003 }
    }

    @Test func aBrokenHeaderIsDamaged() {
        refused(.damaged) { $0.keyBits = 192 }
        refused(.damaged) { $0.headerBytes = 5_000 }
        refused(.damaged) { $0.headerBytes = .max }
        refused(.damaged) { $0.headerBytes = 31 }
        refused(.damaged) { $0.providerName = "Provider" }
        refused(.damaged) { $0.providerName = "" }
        refused(.damaged) { $0.providerName = String(repeating: "p", count: 256) + "\0" }
    }

    @Test func everyCutIsDamaged() {
        let info = StandardTestWriter(keyBits: 256).streams(package: Data(count: 16), password: []).info
        for length in 0..<info.count {
            #expect(throws: OfficeCryptoError.damaged, "\(length)") {
                try EncryptionInfoReader.read(Array(info.prefix(length)))
            }
        }
    }

    @Test func aWrongSizeIsDamaged() throws {
        let streams = StandardTestWriter(keyBits: 128).streams(package: package, password: password.copy())
        let size = Data([UInt8](littleEndian: UInt64(streams.package.count)))
        #expect(throws: OfficeCryptoError.damaged) {
            try unlock((streams.info, size + streams.package.dropFirst(8)), password)
        }
        #expect(throws: OfficeCryptoError.damaged) {
            try unlock((streams.info, streams.package.dropLast(1)), password)
        }
    }

    @Test func aCancelStopsIt() throws {
        let streams = StandardTestWriter(keyBits: 128).streams(package: package, password: password.copy())
        guard case .standard(let info) = try EncryptionInfoReader.read(streams.info) else { return }
        #expect(throws: OfficeCryptoError.cancelled) {
            try StandardDecryptor(info, password: password, isCancelled: { true })
        }
        let decryptor = try StandardDecryptor(info, password: password, isCancelled: { false })
        let sink = MemorySink()
        #expect(throws: OfficeCryptoError.cancelled) {
            try decryptor.decrypt(SpyStream(streams.package), into: sink, isCancelled: { true })
        }
        #expect(sink.bytes.isEmpty)
    }
}
