import ArchiveTestSupport
import Foundation
import Testing
import ZivletCore
import ZivletEngineKit

@testable import EngineArchive

/// One compressed file whose contents could be taken for an archive, or for none.
@Suite struct PlainContentsTests {
    private static let filters: [(String, FormatID, String)] = [
        ("gzip", .gz, "gz"), ("bzip2", .bz2, "bz2"), ("xz", .xz, "xz"), ("zstd", .zst, "zst"), ("lz4", .lz4, "lz4"),
    ]
    private let rig: ArchiveRig

    init() throws { rig = try ArchiveRig() }

    /// The zeros at the start of a disc image look like a TAR's end.
    @Test(arguments: filters) func zerosAreNoEmptyTar(filter: String, format: FormatID, ending: String) async throws {
        for contents in [Data(count: 2_048) + .noise(5_000), Data(count: 512), Data(count: 10_240)] {
            let source = try rig.archive("disc.img.\(ending)", .raw(filter: filter), [.file("x", contents)])
            let done = try await rig.extract(source, format)
            #expect(try DiskItem.all(in: done.output.url).map(\.data) == [contents])
            #expect(done.output.skipped == SkippedItems())
        }
    }

    @Test(arguments: filters) func anEmptyFileComesOutEmpty(filter: String, format: FormatID, ending: String)
        async throws
    {
        let source = try rig.archive("notes.txt.\(ending)", .raw(filter: filter), [.file("x", Data())])
        let done = try await rig.extract(source, format)
        #expect(try DiskItem.all(in: done.output.url).map(\.data) == [Data()])
        #expect(done.output.skipped == SkippedItems(), "It was empty before, and its checksum says so.")
    }

    @Test func bothAreConverted() async throws {
        for contents in [Data(), Data(count: 1_024) + .noise(900)] {
            let source = try rig.file("disc.img.gz", GzipBytes.member(contents))
            let entries = try readAll(try await rig.convert(source, .gz, to: .zip).output.url, as: .zip)
            #expect(entries.map(\.path) == ["disc.img"] && entries.map(\.data) == [contents])
        }
    }

    /// The name says TAR, and a TAR without files has nothing to give.
    @Test func anEmptyTarStaysATar() async throws {
        let source = try rig.file("backup.tar.gz", GzipBytes.member(Data(count: 10_240)))
        await #expect(throws: JobError.self) { try await rig.extract(source, .gz) }
    }

    /// The old form of lz4 has neither an end nor a checksum, so one cut between two blocks looks whole.
    @Test func anOldLZ4FileIsUnchecked() async throws {
        let blocks = [Data.noise(300), Data.noise(200)]
        for count in 1...2 {
            let source = try rig.file("log.lz4", LegacyLZ4.file(Array(blocks.prefix(count))))
            let done = try await rig.extract(source, .lz4)
            #expect(try DiskItem.all(in: done.output.url).map(\.data) == [blocks.prefix(count).reduce(Data(), +)])
            #expect(done.output.skipped == SkippedItems([.unchecked: 1]), "\(count)")
        }
    }

    // MARK: ZIP methods

    @Test(arguments: [9, 6, 97]) func aZIPMethodZivletCannotReadIsNamedAsTheReason(method: Int) async throws {
        var entry = ZipBytes.Entry("big.iso", .noise(500))
        entry.method = method
        let source = try rig.file("big.zip", ZipBytes([.init("a", Data("a".utf8)), entry]).data())
        let refusal = JobError.unsupportedInput(.unsupportedCompression)
        await #expect(throws: refusal) { try await rig.extract(source, .zip) }
        await #expect(throws: refusal) { try await rig.convert(source, .zip, to: .tar) }
    }

    // MARK: Names and counts

    /// As `tar -r` and `tar -u` leave it: the newer one comes last.
    @Test func aNameThatIsTakenIsTold() async throws {
        let source = try rig.archive("a.tar", .tar(), [.file("a.txt", "old"), .file("b"), .file("a.txt", "new")])
        let done = try await rig.extract(source, .tar)
        let items = try DiskItem.all(in: done.output.url)
        #expect(items.map(\.path) == ["a 2.txt", "a.txt", "b"])
        #expect(items.first?.data == Data("new".utf8))
        #expect(done.output.skipped == SkippedItems([.renamed: 1]))
        #expect(try await rig.convert(source, .tar, to: .zip).output.skipped == SkippedItems([.renamed: 1]))
    }

    /// As Finder packs 51,000 files: each has a `._` file beside it.
    @Test func macMetadataDoesNotCountAsItems() async throws {
        let names = (0..<51_000).map { "f\($0)" }
        let source = try rig.archive("mac.zip", .zip, names.flatMap { [.file("._" + $0, "m"), .file($0, "d")] })
        let done = try await rig.convert(source, .zip, to: .tar)
        #expect(done.output.skipped == SkippedItems([.companion: names.count]))
        guard case .read(let facts) = await ArchiveInspector().inspect(source) else {
            Issue.record("refused")
            return
        }
        #expect(facts.entryCount == 2 * names.count)
    }
}
