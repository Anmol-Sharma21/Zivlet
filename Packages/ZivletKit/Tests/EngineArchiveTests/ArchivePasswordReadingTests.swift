import ArchiveTestSupport
import Foundation
import TestSupport
import Testing
import ZivletCore

@testable import EngineArchive

/// The messages `LibArchiveError` goes by, seen from the real library.
@Suite struct ArchivePasswordReadingTests {
    private let dir: TempDir
    private let password = "zv-" + UUID().uuidString

    init() throws { dir = try TempDir() }

    private func zip(_ format: ArchiveWriter.Format) throws -> URL {
        try ArchiveWriter.write(format, [.file("a.txt", "secret text")], to: dir.url.appending(path: "a.zip"))
    }

    @Test(arguments: [true, false]) func rightWrongAndNoPasswordEachHaveTheirAnswer(isAES: Bool) throws {
        let file = try zip(isAES ? .zipAES(password: password) : .zipCrypto(password: password))
        let entries = try readAll(file, as: .zip, password: JobSecret(utf8: password))
        #expect(entries.map(\.data) == [Data("secret text".utf8)] && entries[0].isEncrypted)
        #expect(throws: JobError.passwordRequired) { try readAll(file, as: .zip) }
        #expect(throws: JobError.wrongPassword) { try readAll(file, as: .zip, password: JobSecret(utf8: "not it")) }
    }

    @Test func aPasswordThatIsNotNeededChangesNothing() throws {
        #expect(try readAll(try zip(.zip), as: .zip, password: JobSecret(utf8: password)).count == 1)
    }

    @Test func aPasswordLibarchiveCannotTakeIsRefused() throws {
        let file = try zip(.zipAES(password: password))
        for bytes in [[], [0x61, 0, 0x62]] as [[UInt8]] {
            #expect(throws: JobError.unsupportedInput(.badPassword)) {
                try readAll(file, as: .zip, password: JobSecret(bytes: bytes))
            }
        }
    }

    /// 1 wrong password in 256 passes ZipCrypto's check; what follows is noise, not a damaged archive.
    @Test func aWrongZipCryptoPasswordThatPassesTheCheckIsStillWrong() throws {
        let body = Data("The quick brown fox. ".utf8) + Data(repeating: 65, count: 4000)
        let file = try ArchiveWriter.write(
            .zipCrypto(password: password), [.file("a.txt", body)], to: dir.url.appending(path: "c.zip"))
        for number in 0..<2000 {
            #expect(throws: JobError.wrongPassword, "\(number)") {
                try readAll(file, as: .zip, password: JobSecret(utf8: "wrong \(number)"))
            }
        }
    }

    @Test func damageInAnAESEntryIsNotTheWrongPassword() throws {
        let body = Data.noise(50_000)
        let file = try ArchiveWriter.write(
            .zipAES(password: password), [.file("a.bin", body)], to: dir.url.appending(path: "d.zip"))
        var bytes = try Data(contentsOf: file)
        bytes[20_000] ^= 0xFF
        try bytes.write(to: file)
        #expect(throws: JobError.unsupportedInput(.archiveDamaged)) {
            try readAll(file, as: .zip, password: JobSecret(utf8: password))
        }
    }
}
