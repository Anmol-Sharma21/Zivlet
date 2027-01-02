import ArchiveTestSupport
import Foundation
import Testing
import ZivletCore
import ZivletEngineKit

@testable import EngineArchive

/// Every record of a ZIP's directory comes out as an entry, or the ZIP is refused: libarchive can lose some of them
/// without a word, and whatever Zivlet made of the rest would look whole.
@Suite struct ZipDirectoryCountTests {
    private static let damaged = JobError.unsupportedInput(.archiveDamaged)
    private static let names = ["a.txt", "b.txt", "c.txt", "d.txt"]

    private let rig: ArchiveRig

    init() throws { rig = try ArchiveRig() }

    private func zip(_ change: (inout ZipBytes) -> Void = { _ in }) throws -> URL {
        var bytes = ZipBytes(Self.names.map { .init($0, Data($0.utf8)) })
        change(&bytes)
        return try rig.file("made.zip", bytes.data())
    }

    @Test(arguments: [0, 300, 70_000], [false, true])
    func aWholeDirectoryIsReadOrRefused(prefix: Int, isZIP64: Bool) throws {
        let source = try zip {
            $0.prefix = .noise(prefix)
            $0.hasZIP64End = isZIP64
        }
        // libarchive cannot place a ZIP64 directory with something before it, and calls that damage.
        guard !isZIP64 || prefix == 0 else {
            #expect(throws: Self.damaged) { try readAll(source, as: .zip) }
            return
        }
        #expect(try readAll(source, as: .zip).map(\.path) == Self.names)
    }

    @Test func recordsThatShareAFileAreRefusedOnEveryPath() async throws {
        let source = try zip { $0.entries[2].sharesLocalHeaderOf = 1 }
        let secret = JobSecret(utf8: testPassword())
        await #expect(throws: Self.damaged, "convert") { try await rig.convert(source, .zip, to: .tar) }
        await #expect(throws: Self.damaged, "lock") {
            try await rig.run(
                source, .zip, .protect(ProtectSpec(mode: .lock(nil))),
                secrets: JobSecrets(newUser: secret))
        }
        #expect(await ArchiveInspector().inspect(source) == .refused(Self.damaged))
    }

    @Test func lockedRecordsThatShareAFileAreRefused() async throws {
        let password = testPassword()
        let one = try rig.archive("one.zip", .zipAES(password: password), [.file("a", "first"), .file("b", "second")])
        let directory = try ZipDirectory(one)
        let source = try rig.file("shared.zip", try directory.sharingTheFirstFile())
        let secrets = JobSecrets(input: JobSecret(utf8: password), newUser: JobSecret(utf8: testPassword()))
        for mode in [ProtectSpec.Mode.unlock, .changePassword] {
            await #expect(throws: Self.damaged, "\(mode)") {
                try await rig.run(source, .zip, .protect(ProtectSpec(mode: mode)), secrets: secrets)
            }
        }
    }

    @Test func anEndThatPromisesMoreIsRefused() throws {
        for isZIP64 in [false, true] {
            let source = try zip {
                $0.hasZIP64End = isZIP64
                $0.countError = 1
            }
            #expect(throws: Self.damaged, "\(isZIP64)") { try readAll(source, as: .zip) }
        }
    }

    /// The directory looks shorter than it is, so its first record is taken for something before the archive.
    @Test func aDirectoryThatHidesItsStartIsRefused() throws {
        let source = try zip { $0.sizeError = -51 }
        #expect(throws: Self.damaged) { try readAll(source, as: .zip) }
    }

    /// Older tools wrote more entries than the 16-bit count holds, and left it to overflow. Nothing is missing there.
    @Test func aCountThatWrappedIsNoDamage() async throws {
        let entries = (0..<65_540).map { ZipBytes.Entry("\($0)", Data()) }
        let source = try rig.file("many.zip", ZipBytes(entries).data())
        guard case .read(let facts) = await ArchiveInspector().inspect(source) else {
            Issue.record("refused")
            return
        }
        #expect(facts.entryCount == 65_540)
    }

    @Test func anEmptyZipHasNothingMissing() throws {
        #expect(try readAll(try rig.file("empty.zip", ZipBytes([]).data()), as: .zip).isEmpty)
    }
}
