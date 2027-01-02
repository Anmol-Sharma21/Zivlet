import ArchiveTestSupport
import Darwin
import Foundation
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import EngineArchive

/// Archives made to do harm: each is contained or refused, and nothing appears outside the job's own folder.
@Suite struct HostileArchiveTests {
    private let rig: ArchiveRig
    private let sentinel: URL

    init() throws {
        rig = try ArchiveRig()
        sentinel = try rig.dir.folder("sentinel")
        try rig.dir.file("sentinel/mine.txt", "mine")
    }

    private func zip(_ name: String, _ entries: [ZipBytes.Entry]) throws -> URL {
        try rig.file(name, ZipBytes(entries).data())
    }

    private func expectSentinelUntouched() throws {
        #expect(try FileManager.default.contentsOfDirectory(atPath: sentinel.path) == ["mine.txt"])
        #expect(try String(contentsOf: sentinel.appending(path: "mine.txt"), encoding: .utf8) == "mine")
    }

    @Test(arguments: [FormatID.tar, .gz]) func namesThatLeadOutAreLeftOutAndCounted(target: FormatID) async throws {
        let names = [
            "../sentinel/evil", "/etc/evil", "C:\\evil", "..\\evil", "a/../../evil", "sentinel/../../evil",
            "x/..namedfork/rsrc", "bell\u{7}",
        ]
        let source = try zip("slip.zip", (names + ["good.txt"]).map { .init($0, Data("x".utf8)) })
        let done = try await rig.convert(source, .zip, to: target)
        #expect(try readAll(done.output.url, as: target).map(\.path) == ["good.txt"])
        #expect(done.output.skipped == SkippedItems([.unsafeName: names.count]))
        try expectSentinelUntouched()
    }

    @Test func twinsGetNumbersAndBidiControlsAreShown() async throws {
        let names = ["A.txt", "a.txt", "a.txt", "caf\u{E9}", "cafe\u{301}", "invoice\u{202E}fdp.exe"]
        let source = try zip("twins.zip", names.map { .init($0, Data($0.utf8)) })
        let entries = try readAll(try await rig.convert(source, .zip, to: .tar).output.url, as: .tar)
        #expect(
            entries.map(\.path) == ["A.txt", "a 2.txt", "a 3.txt", "caf\u{E9}", "caf\u{E9} 2", "invoice-fdp.exe"])
        #expect(entries.map(\.data) == names.map { Data($0.utf8) })
    }

    /// A link, then a file "inside" it: the classic way out of the folder.
    @Test func aFileCannotGoThroughALink() async throws {
        let source = try rig.archive(
            "through.tar", .tar(),
            [
                .symlink("out", to: sentinel.path), .file("out/evil"), .symlink("in", to: "."), .file("in/b"),
                .hardlink("hard", to: "/etc/passwd"), .hardlink("hard2", to: "in"),
            ])
        let done = try await rig.convert(source, .tar, to: .gz)
        let entries = try readAll(done.output.url, as: .gz)
        #expect(entries.map(\.path) == ["out/evil", "in/b"])
        #expect(done.output.skipped == SkippedItems([.link: 4]))
        try expectSentinelUntouched()
    }

    @Test func pipesAndDevicesAreLeftOut() async throws {
        let source = try rig.archive(
            "nodes.tar", .tar(),
            [.node("pipe", S_IFIFO), .node("disk", S_IFBLK), .node("tty", S_IFCHR), .file("a")])
        let done = try await rig.convert(source, .tar, to: .zip)
        #expect(try readAll(done.output.url, as: .zip).map(\.path) == ["a"])
        #expect(done.output.skipped == SkippedItems([.special: 3]))
    }

    @Test func tooManyEntriesAreRefused() async throws {
        let entries = (0...100_000).map { TestEntry.file("f\($0)", Data()) }
        let source = try rig.archive("many.zip", .zip, entries)
        await #expect(throws: JobError.unsupportedInput(.tooManyEntries)) {
            try await rig.convert(source, .zip, to: .gz)
        }
    }

    /// 300 MB of zeros in a few hundred KB. It stops before they are written, whether the entry is wanted or not.
    @Test(arguments: ["bomb.bin", "../bomb.bin"]) func aBombIsStopped(name: String) async throws {
        let zeros = TestEntry.file(name, Data(count: 300_000_000))
        for (writer, format) in [(ArchiveWriter.Format.tar(filter: "gzip"), FormatID.gz), (.zip, .zip)] {
            if format == .zip, name.hasPrefix(".") { continue }  // Left out without being unpacked.
            let source = try rig.archive("bomb", writer, [zeros, .file("a")])
            await #expect(throws: JobError.unsupportedInput(.archiveBomb), "\(format)") {
                try await rig.convert(source, format, to: format == .zip ? .tar : .zip)
            }
        }
        let staged = try FileManager.default.subpathsOfDirectory(atPath: rig.dir.url.path)
            .filter { ["staged.tar", "staged.zip"].contains(($0 as NSString).lastPathComponent) }
        #expect(Set(staged.map { ($0 as NSString).pathExtension }).contains("zip"))
        for path in staged {
            let size = try FileManager.default.attributesOfItem(atPath: rig.url(path).path)[.size] as? Int64
            #expect((size ?? 0) < 300_000_000)
        }
    }

    /// What counts against the disk is the file that is written, not what is unpacked on the way into it.
    @Test func onlyTheOutputCountsAgainstTheDisk() async throws {
        let source = try rig.archive("zeros.zip", .zip, [.file("a", Data(count: 20_000_000))])
        let limited = ExecutionContext(outputByteLimit: 1_000_000)
        let done = try await rig.convert(source, .zip, to: .gz, context: limited)
        #expect(done.output.byteCount < 1_000_000)
        await #expect(throws: JobError.diskFull) {
            try await rig.convert(source, .zip, to: .tar, context: limited)
        }
    }

    /// Each is small and far below the ratio's floor; together they pass what an archive of this size may write.
    @Test func manySmallBombsAddUp() async throws {
        let zeros = ZipBytes.Entry("0", Data(count: 4_000_000), deflated: true)
        let entries = (0..<400).map { number in
            var entry = zeros
            entry.name = Array("\(number)".utf8)
            return entry
        }
        await #expect(throws: JobError.unsupportedInput(.archiveBomb)) {
            try await rig.convert(try zip("many.zip", entries), .zip, to: .gz)
        }
    }

    /// Many entries that all point at one packed file. libarchive gives out one of them and says nothing of the rest.
    @Test func overlappingEntriesAreRefused() async throws {
        let first = ZipBytes.Entry("0", Data(count: 4_000_000), deflated: true)
        let others = (1..<400).map { number in
            var entry = first
            entry.name = Array("\(number)".utf8)
            entry.sharesLocalHeaderOf = 0
            return entry
        }
        for entries in [[first] + others, [first, others[0]]] {
            await #expect(throws: JobError.unsupportedInput(.archiveDamaged)) {
                try await rig.convert(try zip("overlap.zip", entries), .zip, to: .gz)
            }
        }
    }

    /// Headers that claim less, or more, than there is.
    @Test(arguments: [10, 5_000_000_000 & 0xFFFF_FFFF, 1_999]) func sizesThatLieAreDamage(claimed: Int) async throws {
        for deflated in [true, false] {
            var entry = ZipBytes.Entry("a.txt", Data(repeating: 65, count: 2_000), deflated: deflated)
            entry.size = claimed
            let source = try zip("lie.zip", [entry])
            for target in [FormatID.tar, .gz] {
                await #expect(throws: JobError.unsupportedInput(.archiveDamaged), "\(deflated)") {
                    try await rig.convert(source, .zip, to: target)
                }
            }
        }
    }

    @Test func aWrongChecksumIsDamage() async throws {
        var entry = ZipBytes.Entry("a.txt", Data("hello".utf8))
        entry.crc ^= 1
        await #expect(throws: JobError.unsupportedInput(.archiveDamaged)) {
            try await rig.convert(try zip("crc.zip", [entry]), .zip, to: .tar)
        }
    }

    /// A few bytes of pax header that describe a file of 8 TB, all of it a hole.
    @Test func aHugeHoleIsABomb() async throws {
        let source = try rig.file("hole.tar", SparseTar.hole(name: "hole", size: 8_000_000_000_000))
        await #expect(throws: JobError.unsupportedInput(.archiveBomb)) {
            try await rig.convert(source, .tar, to: .gz)
        }
    }

    @Test func aSmallHoleIsFilledWithZeros() async throws {
        let source = try rig.file("hole.tar", SparseTar.hole(name: "hole", size: 300_000))
        for target in [FormatID.zip, .gz] {
            let entries = try readAll(try await rig.convert(source, .tar, to: target).output.url, as: target)
            #expect(entries.map(\.data) == [Data(count: 300_000)], "\(target)")
        }
    }

    @Test func aVolumeAloneAsksForTheOthers() async throws {
        let source = try rig.file("set.part1.rar", RAR5Writer.firstVolume("big.bin", .noise(40_000)))
        await #expect(throws: JobError.unsupportedInput(.missingParts)) {
            try await rig.convert(source, .rar, to: .zip)
        }
    }

    /// The reader's memory has no limit of its own for xz (the library turns it off), so the watchdog is what stops a
    /// dictionary of 3 GB from being used. Asking for one costs nothing until it fills.
    @Test func aHugeXZDictionaryIsReadWithoutUsingIt() throws {
        let plain = try rig.archive("a.xz", .raw(filter: "xz"), [.file("x", "small")])
        let source = try rig.file("dictionary.xz", try XZBytes.claimingLargestDictionary(Data(contentsOf: plain)))
        let before = ArchiveWatchdog.processFootprint() ?? 0
        let entries = try readAll(source, as: .xz)
        #expect(entries.map(\.data) == [Data("small".utf8)])
        #expect((ArchiveWatchdog.processFootprint() ?? 0) - before < 1_000_000_000)
    }
}
