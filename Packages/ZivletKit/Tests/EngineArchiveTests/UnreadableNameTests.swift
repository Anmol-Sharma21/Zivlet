import ArchiveTestSupport
import Foundation
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import EngineArchive

/// A name that libarchive can make no text of comes back as no name at all. Its file must not vanish in silence: an
/// extraction counts it, and an archive made from another is not made without it.
@Suite struct UnreadableNameTests {
    private static let isUTF8 = 0x800
    private static let refusal = JobError.unsupportedInput(.unreadableName)
    private static let good = Data("the first file".utf8)
    private static let lost = Data("the file that went missing".utf8)

    private let rig: ArchiveRig
    private let password = testPassword()

    init() throws { rig = try ArchiveRig() }

    /// "café.txt" in Latin-1, which the header says is UTF-8.
    private func zip() throws -> URL {
        var bad = ZipBytes.Entry("caf_.txt", Self.lost, flags: Self.isUTF8)
        bad.name[3] = 0xE9
        return try rig.file("names.zip", ZipBytes([.init("good.txt", Self.good), bad]).data())
    }

    /// The same, but the entries are locked: a ZIP made by the engine, with the one name changed in its headers.
    private func lockedZip() async throws -> URL {
        let plain = try rig.archive("plain.zip", .zip, [.file("good.txt", Self.good), .file("cafe.txt", Self.lost)])
        var bytes = try Data(contentsOf: try await rig.lock(plain, password))
        // Where a header's flags are, seen from its name: in the entry's own and in the directory's.
        for (signature, toName, toFlags) in [(Data([0x50, 0x4B, 3, 4]), 30, 6), (Data([0x50, 0x4B, 1, 2]), 46, 8)] {
            let name = try #require(
                bytes.indices.first {
                    bytes[$0...].starts(with: Data("cafe.txt".utf8)) && $0 >= toName
                        && bytes[($0 - toName)...].starts(with: signature)
                })
            bytes[name + 3] = 0xE9
            bytes[name - toName + toFlags + 1] |= UInt8(Self.isUTF8 >> 8)
        }
        return try rig.file("locked.zip", bytes)
    }

    /// The second name has half a surrogate pair in it.
    private func sevenZip() throws -> URL {
        let bad = Array("bad".utf16) + [0xD800] + Array(".txt".utf16)
        return try rig.file(
            "names.7z", SevenZipBytes.archive([(Array("good.txt".utf16), Self.good), (bad, Self.lost)]))
    }

    private func expectCounted(_ source: URL, _ format: FormatID, secrets: JobSecrets? = nil) async throws {
        let done = try await rig.extract(source, format, secrets: secrets)
        let items = try DiskItem.all(in: done.output.url)
        #expect(items.map(\.path) == ["good.txt"] && items.map(\.data) == [Self.good])
        #expect(done.output.skipped?[.unsafeName] == 1)
    }

    @Test func anExtractionCountsIt() async throws {
        try await expectCounted(try zip(), .zip)
        try await expectCounted(try lockedZip(), .zip, secrets: JobSecrets(input: JobSecret(utf8: password)))
    }

    @Test func soDoesOneOfA7z() async throws { try await expectCounted(try sevenZip(), .sevenZ) }

    @Test(arguments: [FormatID.tar, .gz]) func aConversionIsRefused(target: FormatID) async throws {
        await #expect(throws: Self.refusal) { try await rig.convert(try zip(), .zip, to: target) }
    }

    @Test(arguments: [ZipCipher.aes256, .zipCryptoWeak]) func aLockIsRefused(cipher: ZipCipher) async throws {
        await #expect(throws: Self.refusal) { try await rig.lock(try zip(), password, cipher: cipher) }
    }

    @Test func anUnlockIsRefused() async throws {
        let locked = try await lockedZip()
        await #expect(throws: Self.refusal) { try await rig.unlock(locked, password) }
    }

    @Test func aNewPasswordIsRefused() async throws {
        let locked = try await lockedZip()
        let secrets = JobSecrets(input: JobSecret(utf8: password), newUser: JobSecret(utf8: testPassword()))
        await #expect(throws: Self.refusal) { try await rig.protect(locked, .changePassword, secrets) }
    }

    /// RAR5 keeps the bytes, and the policy makes a name of them.
    @Test func whereTheBytesAreKeptTheFileIsToo() async throws {
        let name = Data("caf".utf8) + [0xE9] + Data(".txt".utf8)
        let rar = RAR5Writer.archive([.init("good.txt", Self.good), .init(bytes: name, Self.lost)])
        let source = try rig.file("names.rar", rar)
        let done = try await rig.extract(source, .rar)
        let items = try DiskItem.all(in: done.output.url)
        #expect(items.compactMap(\.data).sorted { $0.count < $1.count } == [Self.good, Self.lost])
        #expect(done.output.skipped == nil || done.output.skipped == SkippedItems())
    }
}
