import ArchiveTestSupport
import Foundation
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

/// Our own writers of the kinds libarchive only reads.
@Suite struct OtherArchivesTests {
    private let dir: TempDir
    private let body = Data.noise(70_000)

    init() throws { dir = try TempDir() }

    private func file(_ data: Data) throws -> URL {
        let url = dir.url.appending(path: "archive")
        try data.write(to: url)
        return url
    }

    @Test func aRAR5ReadsBack() throws {
        let rar = try file(
            RAR5Writer.archive([
                .init("d", isFolder: true), .init("d/caf\u{E9}.bin", body), .init("l", link: .symlink("d/x")),
                .init("h", link: .hardlink("d/caf\u{E9}.bin")),
            ]))
        let entries = try readAll(rar, as: .rar)
        #expect(entries.map(\.path) == ["d", "d/caf\u{E9}.bin", "l", "h"])
        #expect(entries.map(\.kind) == [.folder, .file, .symlink, .hardlink])
        #expect(entries[1].data == body && entries[2].link == "d/x" && entries[3].link == "d/caf\u{E9}.bin")
    }

    @Test func aCabinetReadsBack() throws {
        let cab = try file(CABWriter.archive([("a.txt", Data("one".utf8)), ("sub\\b.bin", body)]))
        let entries = try readAll(cab, as: .cab)
        #expect(entries.map(\.path) == ["a.txt", "sub/b.bin"] && entries.map(\.data) == [Data("one".utf8), body])
    }

    @Test func anLHAReadsBack() throws {
        let lha = try file(LHAWriter.archive([("a.txt", Data("one".utf8)), ("sub/b.bin", body)]))
        let entries = try readAll(lha, as: .lha)
        #expect(entries.map(\.path) == ["a.txt", "sub/b.bin"] && entries.map(\.data) == [Data("one".utf8), body])
    }

    @Test func partOfASetAsksForTheRest() throws {
        let part = try file(RAR5Writer.firstVolume("big.bin", body))
        #expect(throws: JobError.unsupportedInput(.missingParts)) { try readAll(part, as: .rar) }
    }

    @Test func aRARWithAPasswordIsNotOneZivletOpens() throws {
        let secret = JobSecret(utf8: "any")
        for data in [RAR5Writer.encryptedHeaders(), RAR5Writer.encryptedEntry("a.txt", body)] {
            let rar = try file(data)
            #expect(throws: JobError.unsupportedEncryption) { try readAll(rar, as: .rar) }
            #expect(throws: JobError.unsupportedEncryption) { try readAll(rar, as: .rar, password: secret) }
        }
    }

    /// PKWARE's encrypted directory: even the names are hidden.
    @Test func aZipWithAnEncryptedDirectoryIsNotOneZivletOpens() throws {
        let zip = try file(ZipBytes([.init("a", .noise(400), flags: 1 | 1 << 6 | 1 << 13)]).data())
        #expect(throws: JobError.unsupportedEncryption) { try readAll(zip, as: .zip) }
    }

    @Test func aZipWithStrongEncryptionIsNotOneZivletOpens() throws {
        let zip = try file(ZipBytes([.strong("a.txt")]).data())
        #expect(throws: JobError.unsupportedEncryption) { try readAll(zip, as: .zip) }
        #expect(throws: JobError.unsupportedEncryption) {
            try readAll(zip, as: .zip, password: JobSecret(utf8: "any"))
        }
    }
}
