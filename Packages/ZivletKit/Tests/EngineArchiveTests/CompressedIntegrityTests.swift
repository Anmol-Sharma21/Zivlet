import ArchiveTestSupport
import Foundation
import Testing
import ZivletCore
import ZivletEngineKit

@testable import EngineArchive

/// What a compressed file says about its own contents is checked to the very end. libarchive does not do it: its gzip
/// reader never compares a checksum, and it stops without a word at a later part it does not recognise.
@Suite struct CompressedIntegrityTests {
    private static let damaged = JobError.unsupportedInput(.archiveDamaged)
    private static let text = Data("one line of text\n".utf8)

    private let rig: ArchiveRig

    init() throws { rig = try ArchiveRig() }

    private func tar(padding: Int = 0) throws -> Data {
        try Data(contentsOf: rig.archive("plain.tar", .tar(), [.file("a.txt", Self.text)])) + Data(count: padding)
    }

    private func compressed(_ data: Data, _ filter: String) throws -> Data {
        try Data(contentsOf: rig.archive("part", .raw(filter: filter), [.file("x", data)]))
    }

    private func expectDamaged(_ data: Data, _ format: FormatID, named name: String, _ why: Comment) async throws {
        let source = try rig.file(name, data)
        #expect(throws: Self.damaged, why) { try readAll(source, as: format) }
        for target in [FormatID.zip, .tar] where ConversionPair.archives.contains(.init(source: format, target: target))
        {
            await #expect(throws: Self.damaged, why) { try await rig.convert(source, format, to: target) }
        }
    }

    @Test func aChangedByteInATarGzIsDamage() async throws {
        let tar = try tar()
        let whole = GzipBytes.member(tar)
        let entries = try readAll(try rig.file("fine.tar.gz", whole), as: .gz)
        #expect(entries.map(\.data) == [Self.text])
        let place = try #require(whole.range(of: Self.text)).lowerBound
        try await expectDamaged(whole.flipped(at: place), .gz, named: "a.tar.gz", "the contents")
        try await expectDamaged(whole.flipped(at: -1), .gz, named: "a.tar.gz", "the length")
        try await expectDamaged(whole.flipped(at: -8), .gz, named: "a.tar.gz", "the checksum")
    }

    /// The tar is over long before the gzip file is, and its checksum comes last.
    @Test(arguments: [("gzip", FormatID.gz), ("bzip2", .tbz2), ("xz", .txz), ("lz4", .tlz4)])
    func theCheckAfterTheTarsEndCounts(filter: String, format: FormatID) async throws {
        let whole = try compressed(try tar(padding: 400_000), filter)
        #expect(try readAll(try rig.file("fine", whole), as: format).map(\.data) == [Self.text])
        try await expectDamaged(whole.flipped(at: -2), format, named: "late", "\(filter)")
    }

    @Test func partsOfAGzipFileAreReadOneAfterTheOther() async throws {
        let parts = GzipBytes.member(Self.text) + GzipBytes.member(Data()) + GzipBytes.member(.noise(70_000))
        for padding in [0, 1, 70_000] {
            let source = try rig.file("log.gz", parts + Data(count: padding))
            let entries = try readAll(try await rig.convert(source, .gz, to: .zip).output.url, as: .zip)
            #expect(entries.map(\.data) == [Self.text + .noise(70_000)], "\(padding)")
        }
    }

    /// Each came out short, or with more behind it than it said, and without an error.
    @Test(arguments: [("gzip", FormatID.gz), ("bzip2", .bz2), ("lz4", .lz4), ("xz", .xz), ("zstd", .zst)])
    func aBrokenLaterPartIsDamage(filter: String, format: FormatID) async throws {
        let (first, second) = (try compressed(Self.text, filter), try compressed(.noise(3_000), filter))
        let whole = try rig.file("whole", first + second)
        #expect(try readAll(whole, as: format).map(\.data) == [Self.text + .noise(3_000)])
        let suffix = format.rawValue
        try await expectDamaged(first + second.flipped(at: 0), format, named: "a.\(suffix)", "the next header")
        try await expectDamaged(first + Data("more text".utf8), format, named: "a.\(suffix)", "other bytes")
        try await expectDamaged(first + second.prefix(3), format, named: "a.\(suffix)", "the start of a header")
    }

    @Test func nothingButZerosMayFollowTheZeros() async throws {
        let part = GzipBytes.member(Self.text)
        try await expectDamaged(part + Data(count: 600) + part, .gz, named: "a.gz", "a part after the padding")
    }

    /// A file that says it is a tar, and whose contents are not one, is damaged. As one unnamed file it would come out
    /// as a broken "backup.tar" that looks fine.
    @Test(arguments: ["backup.tar.gz", "BACKUP.TGZ", "a.b.Tar.Gz"])
    func aNameThatSaysTarHoldsATar(name: String) async throws {
        let contents = try tar().flipped(at: 10)
        try await expectDamaged(GzipBytes.member(contents), .gz, named: name, "a tar with a broken header")
        #expect(throws: JobError.unsupportedInput(.unknownFormat)) {
            try readAll(try rig.file(name, Self.text), as: .gz)
        }
        let other = try rig.file("notes.txt.gz", GzipBytes.member(contents))
        #expect(
            try readAll(try await rig.convert(other, .gz, to: .zip).output.url, as: .zip).map(\.path) == ["notes.txt"])
    }

    @Test func aDateInAGzipFileIsKept() throws {
        let source = try rig.file("a.gz", GzipBytes.member(Self.text, modified: 1_600_000_000))
        #expect(try readAll(source, as: .gz).map(\.modified) == [1_600_000_000])
    }

    @Test(arguments: [FormatID.gz, .bz2, .xz, .zst, .lz4]) func cancellingStopsTheUnpacking(format: FormatID) throws {
        let filter = try #require(
            ["gz": "gzip", "bz2": "bzip2", "xz": "xz", "zst": "zstd", "lz4": "lz4"][format.rawValue])
        let source = try rig.file("a", try compressed(.noise(300_000), filter))
        let set = try #require(ArchiveReaderSet.sets(for: format).last)
        let flag = CancellationFlag()
        #expect(throws: JobError.cancelled) {
            try LibArchiveSession.run { () throws(JobError) in
                let reader = try LibArchiveReader(source, set, flag: flag)
                _ = try reader.next()
                flag.cancel()
                while try reader.read() != nil {}
            }
        }
    }
}
