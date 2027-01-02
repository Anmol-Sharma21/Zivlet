import ArchiveTestSupport
import Foundation
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import EngineArchive

@Suite struct ArchiveInspectorTests {
    private let rig: ArchiveRig
    private let inspector = ArchiveInspector()

    init() throws { rig = try ArchiveRig() }

    private func facts(_ url: URL) async throws -> ArchiveFacts {
        guard case .read(let facts) = await inspector.inspect(url) else {
            throw JobError.unsupportedInput(.archiveDamaged)
        }
        return facts
    }

    @Test func itTellsPlainLockedAndMixedApart() async throws {
        let entries: [TestEntry] = [.folder("d"), .file("d/a", "a"), .file("b", "b"), .file("none", Data())]
        let plain = try rig.archive("plain.zip", .zip, entries)
        let aes = try rig.archive("aes.zip", .zipAES(password: "pw"), entries)
        let weak = try rig.archive("weak.zip", .zipCrypto(password: "pw"), [.file("w", "w")])
        let mixed = try rig.file("mixed.zip", try ZipDirectory.joined([plain, weak]))
        #expect(
            try await facts(plain) == ArchiveFacts(entryCount: 4, filledCount: 2, encryptedCount: 0, weakCount: 0))
        #expect(
            try await facts(aes) == ArchiveFacts(entryCount: 4, filledCount: 2, encryptedCount: 2, weakCount: 0))
        #expect(
            try await facts(mixed) == ArchiveFacts(entryCount: 5, filledCount: 3, encryptedCount: 1, weakCount: 1))
        #expect(try await facts(mixed).isLocked)
        #expect(try await !facts(plain).isLocked)
    }

    @Test func whatItCannotReadIsRefusedWithTheReason() async throws {
        let strong = try rig.file("strong.zip", ZipBytes([.strong("a")]).data())
        #expect(await inspector.inspect(strong) == .refused(.unsupportedEncryption))
        let text = try rig.file("text.zip", Data("just text".utf8))
        #expect(await inspector.inspect(text) == .refused(.unsupportedInput(.unknownFormat)))
        let cut = try rig.file(
            "cut.zip", try Data(contentsOf: rig.archive("a.zip", .zip, [.file("a", .noise(9_000))])).prefix(4_000))
        #expect(await inspector.inspect(cut) == .refused(.unsupportedInput(.archiveDamaged)))
        let many = try rig.archive("many.zip", .zip, (0...100_000).map { .file("f\($0)", Data()) })
        #expect(await inspector.inspect(many) == .refused(.unsupportedInput(.tooManyEntries)))
    }

    @Test func factsThatDoNotFitTogetherAreNotDecoded() throws {
        let good = ArchiveFacts(entryCount: 3, filledCount: 2, encryptedCount: 2, weakCount: 1)
        #expect(try JSONDecoder().decode(ArchiveFacts.self, from: JSONEncoder().encode(good)) == good)
        for text in [
            #"{"entryCount":1,"filledCount":2,"encryptedCount":0,"weakCount":0}"#,
            #"{"entryCount":1,"filledCount":1,"encryptedCount":2,"weakCount":0}"#,
            #"{"entryCount":1,"filledCount":1,"encryptedCount":0,"weakCount":1}"#,
            #"{"entryCount":-1,"filledCount":-1,"encryptedCount":-1,"weakCount":-1}"#,
        ] {
            #expect(throws: DecodingError.self) {
                try JSONDecoder().decode(ArchiveFacts.self, from: Data(text.utf8))
            }
        }
    }
}
