import Foundation
import OfficeTestSupport
import TestSupport
import Testing

@testable import EngineOfficeCrypto

extension TestContainer {
    /// An Office 2007 file. `change` damages its encrypted package.
    static func standard(
        _ package: Data, _ password: SecureBytes, in dir: TempDir, change: (inout Data) -> Void = { _ in }
    ) throws -> URL {
        var streams = StandardTestWriter(keyBits: 128).streams(package: package, password: password.copy())
        change(&streams.package)
        return try write("Legacy.docx", in: dir) { output in
            let container = CFBWriter(output: output, version: .v3)
            try container.writeAll(streams.package)
            try container.finish(root: [
                .largeStream(try CFBName("EncryptedPackage")), .stream(try CFBName("EncryptionInfo"), streams.info),
            ])
        }
    }
}

/// Opening a locked file: the password, then the check of the whole package, then the package.
@Suite("Locked packages")
struct LockedPackageTests {
    let dir: TempDir
    let package = OOXMLFixtures.docx.package(.small)
    let password = randomPassword()

    init() throws { dir = try TempDir() }

    private func open(_ url: URL, _ password: SecureBytes) throws -> Data {
        let opened = try LockedPackage(CFBReader(mapping: url)).open(password, isCancelled: { false })
        let sink = MemorySink()
        try opened.write(to: sink, isCancelled: { false })
        #expect(opened.byteCount == sink.bytes.count)
        return sink.bytes
    }

    @Test func bothEncryptionsOpen() throws {
        #expect(try open(TestContainer.locked(package, password, in: dir), password) == package)
        #expect(try open(TestContainer.standard(package, password, in: dir), password) == package)
    }

    /// The file is changed too, so a check made before the password's would give the other error.
    @Test func aWrongPasswordIsToldBeforeAChangedPackage() throws {
        let locked = try TestContainer.locked(package, password, in: dir)
        var bytes = try Data(contentsOf: locked)
        bytes[20_000] ^= 1
        try bytes.write(to: locked)
        #expect(throws: OfficeCryptoError.wrongPassword) { try open(locked, randomPassword()) }
        #expect(throws: OfficeCryptoError.integrityFailed) { try open(locked, password) }

        let legacy = try TestContainer.standard(package, password, in: dir) { $0[20_000] ^= 1 }
        #expect(throws: OfficeCryptoError.wrongPassword) { try open(legacy, randomPassword()) }
        #expect(throws: OfficeCryptoError.integrityFailed) { try open(legacy, password) }
    }

    /// Anywhere in an Office 2007 file's parts; its encryption notices nothing itself.
    @Test func aChangedOffice2007PackageIsRefused() throws {
        for place in [8, 60, 5_000, 100_000, package.count - 600] {
            let url = try TestContainer.standard(package, password, in: dir) { $0[place] ^= 1 }
            #expect(throws: OfficeCryptoError.integrityFailed, "byte \(place)") { try open(url, password) }
        }
    }

    /// Two whole encrypted blocks swapped: each still decrypts to sound text.
    @Test func swappedBlocksAreRefused() throws {
        let url = try TestContainer.standard(package, password, in: dir) { stream in
            let (one, two) = (stream[20_008..<20_024], stream[30_008..<30_024])
            stream.replaceSubrange(20_008..<20_024, with: Data(two))
            stream.replaceSubrange(30_008..<30_024, with: Data(one))
        }
        #expect(throws: OfficeCryptoError.integrityFailed) { try open(url, password) }
    }

    @Test func packageBytesCanBeReadAnywhere() throws {
        let streams = StandardTestWriter(keyBits: 256).streams(package: package, password: password.copy())
        guard case .standard(let info) = try EncryptionInfoReader.read(streams.info) else { return }
        let decryptor = try StandardDecryptor(info, password: password, isCancelled: { false })
        let bytes = try StandardPackageBytes(decryptor, SpyStream(streams.package))
        #expect(bytes.count == package.count)
        for range in [0..<1, 4_090..<4_100, 1..<9_000, 100_000..<100_016, (package.count - 3)..<package.count] {
            var found = [UInt8](repeating: 0, count: range.count)
            try found.withUnsafeMutableBytes { try bytes.fill($0, from: range.lowerBound) }
            #expect(found == [UInt8](package[range]), "\(range)")
        }
        var one: [UInt8] = [0]
        #expect(throws: OfficeCryptoError.damaged) {
            try one.withUnsafeMutableBytes { try bytes.fill($0, from: package.count) }
        }
    }
}
