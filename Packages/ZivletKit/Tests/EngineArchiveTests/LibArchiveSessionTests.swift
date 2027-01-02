import ArchiveTestSupport
import CArchive
import Darwin
import Foundation
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import EngineArchive

@Suite struct LibArchiveSessionTests {
    private let dir: TempDir

    init() throws { dir = try TempDir() }

    private func url(_ name: String) -> URL { dir.url.appending(path: name) }

    @Test func theLibraryIsTheVendoredOneWithItsCompressors() {
        let details = String(cString: archive_version_details())
        for part in ["libarchive 3.8.11", "liblzma/5.8.4", "libzstd/1.5.7", "liblz4/1.10.0"] {
            #expect(details.contains(part), "\(details)")
        }
    }

    /// Swift's test process never calls `setlocale`, so its locale is "C"; the names are right all the same.
    @Test func namesAreUTF8WhateverTheProcessLocale() throws {
        #expect(setlocale(LC_CTYPE, nil).map { String(cString: $0) } == "C")
        let zip = try ArchiveWriter.write(.zip, [.file("caf\u{E9}/\u{65E5}\u{672C}.txt")], to: url("a.zip"))
        let sevenZip = try ArchiveWriter.write(.sevenZip, [.file("caf\u{E9}.txt")], to: url("a.7z"))
        #expect(try readAll(zip, as: .zip).map(\.path) == ["caf\u{E9}/\u{65E5}\u{672C}.txt"])
        #expect(try readAll(sevenZip, as: .sevenZ).map(\.path) == ["caf\u{E9}.txt"])
    }

    @Test func theThreadGetsItsOwnLocaleBack() throws {
        let before = uselocale(nil)
        try LibArchiveSession.run { () throws(JobError) in #expect(uselocale(nil) != before) }
        #expect(uselocale(nil) == before)
        #expect(throws: JobError.cancelled) { try LibArchiveSession.run { () throws(JobError) in throw .cancelled } }
        #expect(uselocale(nil) == before)
    }

    /// What each kind of file is read as, from the library's own writers.
    @Test(arguments: [
        (ArchiveWriter.Format.zip, FormatID.zip), (.sevenZip, .sevenZ), (.tar(), .tar), (.cpio, .cpio),
        (.iso9660, .iso), (.tar(filter: "gzip"), .gz), (.tar(filter: "bzip2"), .tbz2), (.tar(filter: "bzip2"), .bz2),
        (.tar(filter: "xz"), .txz), (.tar(filter: "xz"), .xz), (.tar(filter: "zstd"), .tzst),
        (.tar(filter: "zstd"), .zst), (.tar(filter: "lz4"), .tlz4), (.tar(filter: "lz4"), .lz4),
    ])
    func everyKindReadsBack(writer: ArchiveWriter.Format, format: FormatID) throws {
        let body = Data("Zivlet ".utf8) + Data(repeating: 7, count: 200_000)
        let file = try ArchiveWriter.write(writer, [.folder("d"), .file("d/a.txt", body)], to: url("archive"))
        let entries = try readAll(file, as: format)
        #expect(entries.first { $0.kind == .file }?.data == body)
        #expect(entries.contains { $0.kind == .file && $0.path.lowercased() == "d/a.txt" })
    }

    @Test(arguments: [("gzip", FormatID.gz), ("bzip2", .bz2), ("xz", .xz), ("zstd", .zst), ("lz4", .lz4)])
    func oneCompressedFileIsOneEntry(filter: String, format: FormatID) throws {
        let file = try ArchiveWriter.write(.raw(filter: filter), [.file("x", "one file")], to: url("log"))
        #expect(try readAll(file, as: format).map(\.data) == [Data("one file".utf8)])
    }

    /// Only what the name says: no other archive format, no script-like one, and no text.
    @Test func whatIsNotOnTheListIsNotRead() throws {
        let unknown = JobError.unsupportedInput(.unknownFormat)
        try dir.file("list.tar", "#mtree\n/set type=file\n./etc/passwd mode=0644\n")
        try dir.file("text.gz", "just text")
        try Data([0x8B, 0x02, 0x80, 0x64, 0x61, 0x74, 0x61, 0x03]).write(to: url("brotli.gz"))
        #expect(throws: unknown) { try readAll(url("list.tar"), as: .tar) }
        #expect(throws: unknown) { try readAll(url("text.gz"), as: .gz) }
        #expect(throws: unknown) { try readAll(url("brotli.gz"), as: .gz) }
        let tar = try ArchiveWriter.write(.tar(), [.file("a")], to: url("plain.tar"))
        #expect(throws: unknown) { try readAll(tar, as: .gz) }
        #expect(throws: unknown) { try readAll(tar, as: .zip) }
        #expect(ArchiveReaderSet.sets(for: .pdf).isEmpty)
    }

    /// The raw format takes any bytes at all, so it may only follow the one compression the name promises.
    @Test func rawIsOnlyForOneCompressedFile() {
        for format in FormatID.allCases {
            for set in ArchiveReaderSet.sets(for: format) where set.formats.contains(.raw) {
                #expect(set.isOneFile && set.filters.count == 1, "\(format)")
            }
        }
    }

    @Test func aCompressedFileInACompressedFileIsRefused() throws {
        let inner = try ArchiveWriter.write(.tar(filter: "gzip"), [.file("a")], to: url("inner.tar.gz"))
        let outer = try ArchiveWriter.write(
            .raw(filter: "gzip"), [.file("x", try Data(contentsOf: inner))], to: url("outer.gz"))
        #expect(throws: JobError.unsupportedInput(.unknownFormat)) { try readAll(outer, as: .gz) }
    }

    /// lrzip, lzop and grzip files are ones libarchive can only read by running a program of that name.
    @Test(
        arguments: [
            [0x4C, 0x52, 0x5A, 0x49, 0, 6], [0x89, 0x4C, 0x5A, 0x4F, 0, 0x0D, 0x0A, 0x1A, 0x0A],
            [0x47, 0x52, 0x5A, 0x69, 0x70, 0x49, 0x49, 0, 2, 4, 0x3A, 0x29],
        ] as [[UInt8]])
    func aFileThatNeedsAnotherProgramIsRefused(magic: [UInt8]) throws {
        try (Data(magic) + Data(count: 4096)).write(to: url("needs-help"))
        for format in FormatID.allCases where !ArchiveReaderSet.sets(for: format).isEmpty {
            #expect(throws: JobError.unsupportedInput(.unknownFormat), "\(format)") {
                try readAll(url("needs-help"), as: format)
            }
        }
    }

    /// libarchive says ARCHIVE_WARN for a compression it would leave to another program, and then none is turned on.
    @Test func everyCompressionIsInTheLibraryItself() throws {
        for filter in ArchiveReaderSet.Filter.allCases {
            let archive = try #require(archive_read_new())
            defer { archive_read_free(archive) }
            #expect(ArchiveReaderSet.enable(filter, on: archive) == ARCHIVE_OK, "\(filter)")
        }
    }

    /// libarchive would fold `._a` into `a` by itself, and nobody could say what was left out.
    @Test(arguments: [ArchiveWriter.Format.zip, .tar()])
    func macMetadataIsShownAndNotApplied(format: ArchiveWriter.Format) throws {
        let entries: [TestEntry] = [.file("._a", "meta"), .file("a"), .file("__MACOSX/._a", "meta")]
        let file = try ArchiveWriter.write(format, entries, to: url("mac"))
        #expect(try readAll(file, as: format == .zip ? .zip : .tar).map(\.path) == ["._a", "a", "__MACOSX/._a"])
    }

    @Test func onlyARegularFileIsOpened() throws {
        let zip = try ArchiveWriter.write(.zip, [.file("a")], to: url("a.zip"))
        try FileManager.default.createSymbolicLink(at: url("link.zip"), withDestinationURL: zip)
        #expect(mkfifo(url("pipe.zip").path, 0o600) == 0)
        for name in ["link.zip", "pipe.zip", ""] {
            #expect(throws: JobError.unsupportedInput(.notAFile), "\(name)") { try readAll(url(name), as: .zip) }
        }
        #expect(throws: JobError.unsupportedInput(.unreadable)) { try readAll(url("none.zip"), as: .zip) }
    }

    /// The header of entry 2 is flawed (its checksum is right, its name is not UTF-8): it is read, not dropped.
    @Test func anEntryWithAWarningIsKept() throws {
        let latin = TestEntry(path: [0x63, 0x61, 0x66, 0xE9], data: Data("x".utf8))
        let zip = try ArchiveWriter.write(.sevenZip, [.file("a"), .file("b")], to: url("a.7z"))
        #expect(try readAll(zip, as: .sevenZ).count == 2)
        let tar = try ArchiveWriter.write(.tar(), [.file("a"), latin, .file("b")], to: url("a.tar"))
        let entries = try readAll(tar, as: .tar)
        #expect(entries.count == 3 && entries[1].data == Data("x".utf8))
    }

    @Test func aTruncatedArchiveIsDamaged() throws {
        let body = Data.noise(200_000)
        for (format, id) in [(ArchiveWriter.Format.zip, FormatID.zip), (.tar(), .tar), (.tar(filter: "gzip"), .gz)] {
            let file = try ArchiveWriter.write(format, [.file("a", body)], to: url("cut"))
            let whole = try Data(contentsOf: file)
            try whole.prefix(whole.count / 2).write(to: file)
            #expect(throws: JobError.unsupportedInput(.archiveDamaged), "\(id)") { try readAll(file, as: id) }
        }
    }
}
