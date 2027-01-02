import ArchiveTestSupport
import Darwin
import Foundation
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import EngineArchive

/// What stands after the mark that ends a TAR: libarchive never looks, so the user hears of it, and it has the limits
/// that everything else unpacked has.
@Suite struct TrailingDataTests {
    private static let told = SkippedItems([.trailingData: 1])
    private static let block = 512

    private let rig: ArchiveRig

    init() throws { rig = try ArchiveRig() }

    private func tar(_ name: String) throws -> Data {
        try Data(contentsOf: try rig.archive("part.tar", .tar(), [.file(name, Data.noise(900))]))
    }

    private func packed(_ data: Data, _ filter: String) throws -> URL {
        try rig.archive("s.tar.\(filter)", .raw(filter: filter), [.file("x", data)])
    }

    private func expectOnlyTheFirst(_ source: URL, _ format: FormatID) async throws {
        let done = try await rig.extract(source, format)
        #expect(try DiskItem.all(in: done.output.url).map(\.path) == ["a"])
        #expect(done.output.skipped == Self.told)
    }

    @Test func twoJoinedTarsAreToldOf() async throws {
        try await expectOnlyTheFirst(try rig.file("s.tar", try tar("a") + tar("b")), .tar)
    }

    @Test(arguments: [(FormatID.gz, "gzip"), (.tbz2, "bzip2"), (.txz, "xz"), (.tzst, "zstd")])
    func soAreTwoThatWerePackedTogether(format: FormatID, filter: String) async throws {
        try await expectOnlyTheFirst(try packed(try tar("a") + tar("b"), filter), format)
    }

    @Test func aConversionTellsItToo() async throws {
        let source = try rig.file("s.tar", try tar("a") + tar("b"))
        #expect(try await rig.convert(source, .tar, to: .zip).output.skipped == Self.told)
    }

    /// Far behind a hole, and as little as one byte.
    @Test func itIsFoundWhereverItIs() async throws {
        let first = try tar("a")
        let source = try rig.file("s.tar", first)
        let file = open(source.path, O_WRONLY)
        defer { close(file) }
        #expect(pwrite(file, [1], 1, 40_000_000_000) == 1)
        try await expectOnlyTheFirst(source, .tar)
        try await expectOnlyTheFirst(try packed(first + Data(count: 300_000) + [1], "gzip"), .gz)
    }

    /// Tapes come in large blocks, and every program fills the last one up.
    @Test func zerosAreNoData() async throws {
        let padded = try tar("a") + Data(count: 200 * Self.block)
        for (source, format) in [
            (try rig.file("s.tar", padded), FormatID.tar), (try packed(padded, "gzip"), .gz),
        ] {
            #expect(try await rig.extract(source, format).output.skipped == SkippedItems(), "\(format)")
        }
    }

    /// GNU tar can spread an archive over tapes, and begins each further one with the rest of a file.
    @Test(arguments: [false, true]) func aFurtherPartOfATarAsksForTheOthers(isPacked: Bool) async throws {
        var part = try tar("a") + Data()
        part[156] = UInt8(ascii: "M")
        part.replaceSubrange(148..<156, with: Data(repeating: 0x20, count: 8))
        let sum = part.prefix(Self.block).reduce(0) { $0 + Int($1) }
        part.replaceSubrange(148..<156, with: Data((String(format: "%06o", sum) + "\0 ").utf8))
        let source = isPacked ? try packed(part, "gzip") : try rig.file("s.tar", part)
        await #expect(throws: JobError.unsupportedInput(.missingParts)) {
            try await rig.extract(source, isPacked ? .gz : .tar)
        }
    }

    // MARK: Limits

    /// Hands out the same zeros for ever, or so it seems.
    private final class Endless: UnpackedBytes {
        private static let blockBytes = 1 << 20
        private static let blocks = 3_000
        private let zeros = UnsafeMutableRawBufferPointer.allocate(byteCount: blockBytes, alignment: 16)
        private(set) var count = 0
        let consumed: Int64 = 1_000
        let modified: timespec? = nil

        init() { _ = zeros.initializeMemory(as: UInt8.self, repeating: 0) }
        deinit { zeros.deallocate() }

        func next() throws(JobError) -> UnsafeRawBufferPointer? {
            count += 1
            return count > Self.blocks ? nil : UnsafeRawBufferPointer(zeros)
        }
    }

    @Test func whatFollowsTheEndIsNotUnpackedForEver() throws {
        let bytes = Endless()
        let source = UnpackedSource(bytes, archiveBytes: 1_000)
        #expect(throws: JobError.unsupportedInput(.archiveBomb)) { try source.finish() }
        #expect(bytes.count < 200)
    }

    @Test func aBombAfterTheEndIsRefused() async throws {
        let source = try packed(try tar("a") + Data(count: 120_000_000), "bzip2")
        await #expect(throws: JobError.unsupportedInput(.archiveBomb)) { try await rig.extract(source, .tbz2) }
    }
}
