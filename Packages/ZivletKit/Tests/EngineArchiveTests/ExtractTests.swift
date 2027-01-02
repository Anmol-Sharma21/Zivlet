import ArchiveTestSupport
import Darwin
import Foundation
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import EngineArchive

/// One file or folder of an extraction, as it is on the disk.
struct DiskItem: Equatable {
    let path: String
    /// Nil for a folder.
    let data: Data?
    /// Where a link leads, as it is on the disk.
    let link: String?
    let mode: UInt16
    let modified: Int

    static func all(in folder: URL, inside top: String? = nil) throws -> [DiskItem] {
        try StagedTree.check(folder, publishing: top).items.map { item in
            var info = stat()
            #expect(lstat(folder.path + "/" + item.path, &info) == 0)
            let isLink = info.st_mode & S_IFMT == S_IFLNK
            let place = folder.path + "/" + item.path
            return DiskItem(
                path: item.path,
                data: item.isFolder || isLink ? nil : try Data(contentsOf: folder.appending(path: item.path)),
                link: isLink ? try FileManager.default.destinationOfSymbolicLink(atPath: place) : nil,
                mode: info.st_mode & 0o7777, modified: info.st_mtimespec.tv_sec)
        }
    }
}

extension ArchiveRig {
    func extract(
        _ source: URL, _ format: FormatID, volumes: [URL] = [], secrets: JobSecrets? = nil,
        context: ExecutionContext = ExecutionContext()
    ) async throws -> Done {
        let items = try volumes.map { try InputItem(url: $0, format: format, byteCount: 0) }
        return try await run(source, format, .extract(ExtractSpec(volumes: items)), secrets: secrets, context: context)
    }
}

@Suite("EXTRACT, one kind of archive after the other") struct ExtractTests {
    private static let date = 1_700_000_000
    private static let text = Data("some text\n".utf8)
    private static let noise = Data.noise(70_000)
    private static let trees: [(FormatID, String, ArchiveWriter.Format)] = [
        (.zip, "s.zip", .zip), (.sevenZ, "s.7z", .sevenZip), (.tar, "s.tar", .tar()),
        (.gz, "s.tar.gz", .tar(filter: "gzip")), (.tbz2, "s.tar.bz2", .tar(filter: "bzip2")),
        (.txz, "s.tar.xz", .tar(filter: "xz")), (.tzst, "s.tar.zst", .tar(filter: "zstd")),
        (.tlz4, "s.tar.lz4", .tar(filter: "lz4")), (.cpio, "s.cpio", .cpio), (.iso, "s.iso", .iso9660),
    ]

    private let rig: ArchiveRig

    init() throws { rig = try ArchiveRig() }

    @Test(arguments: trees)
    func filesFoldersAndDatesComeBack(format: FormatID, name: String, writer: ArchiveWriter.Format) async throws {
        let source = try rig.archive(
            name, writer,
            [.folder("d"), .file("d/a.txt", Self.text), .folder("empty"), .file("b.bin", Self.noise)])
        let done = try await rig.extract(source, format)
        let items = try DiskItem.all(in: done.output.url)
        #expect(items.map(\.path) == ["b.bin", "d", "d/a.txt", "empty"])
        #expect(items.map(\.data) == [Self.noise, nil, Self.text, nil])
        #expect(items.allSatisfy { $0.modified == Self.date }, "\(items.map(\.modified))")
        #expect(items.allSatisfy { $0.mode & 0o7022 == 0 && $0.mode & 0o600 == 0o600 })
        #expect(done.output.isTree && done.output.itemCount == 4 && done.output.publishedItem == nil)
        #expect(done.output.format == format && done.output.skipped == SkippedItems())
        #expect(done.output.byteCount == Int64(Self.noise.count + Self.text.count))
    }

    @Test func rarCabinetAndLHAComeBack() async throws {
        let files = [("a.txt", Self.text), ("sub/b.bin", Self.noise)]
        let archives: [(String, FormatID, Data)] = [
            ("s.rar", .rar, RAR5Writer.archive(files.map { .init($0.0, $0.1) })),
            ("old.rar", .rar, RAR4Writer.archive(files.map { (name: $0.0, data: $0.1) })),
            ("s.cab", .cab, CABWriter.archive(files.map { (name: $0.0, data: $0.1) })),
            ("s.lzh", .lha, LHAWriter.archive(files.map { (name: $0.0, data: $0.1) })),
        ]
        for (name, format, data) in archives {
            let done = try await rig.extract(try rig.file(name, data), format)
            let items = try DiskItem.all(in: done.output.url)
            #expect(items.map(\.path) == ["a.txt", "sub", "sub/b.bin"], "\(name)")
            #expect(items.compactMap(\.data) == [Self.text, Self.noise], "\(name)")
        }
    }

    @Test(arguments: [
        (FormatID.gz, "gzip"), (.bz2, "bzip2"), (.xz, "xz"), (.zst, "zstd"), (.lz4, "lz4"),
    ])
    func oneCompressedFileBecomesThatFile(format: FormatID, filter: String) async throws {
        let source = try rig.archive("log.\(format.rawValue)", .raw(filter: filter), [.file("x", Self.noise)])
        let done = try await rig.extract(source, format)
        #expect(done.output.publishedItem == "log" && done.output.itemCount == 1)
        #expect(try DiskItem.all(in: done.output.url).map(\.data) == [Self.noise])
    }

    /// `Photos.zip` gives `Photos`, not `Photos Extracted/Photos`.
    @Test func oneTopFolderIsPublishedItself() async throws {
        let one = try rig.archive("Photos.zip", .zip, [.file("Photos/a"), .file("Photos/b/c"), .file(".DS_Store")])
        let done = try await rig.extract(one, .zip)
        #expect(done.output.publishedItem == "Photos")
        let hidden = try rig.archive("h.zip", .zip, [.file(".ssh/config")])
        #expect(try await rig.extract(hidden, .zip).output.publishedItem == nil)
    }

    /// A read-only folder takes its files all the same, and keeps its bits and its date.
    @Test func modesAndDatesComeLast() async throws {
        let source = try rig.archive(
            "s.tar", .tar(), [.folder("d", mode: 0o555), .file("d/run", mode: 0o4777), .file("d/shut", mode: 0o000)])
        let items = try DiskItem.all(in: try await rig.extract(source, .tar).output.url)
        #expect(items.map(\.mode) == [0o755, 0o755, 0o644])
        #expect(items.allSatisfy { $0.modified == Self.date })
    }

    @Test func aHardlinkBecomesACopy() async throws {
        let source = try rig.archive(
            "s.tar", .tar(), [.file("a", Self.text), .hardlink("b", to: "a"), .symlink("l", to: "a")])
        let done = try await rig.extract(source, .tar)
        let items = try DiskItem.all(in: done.output.url)
        #expect(items.map(\.path) == ["a", "b", "l"] && items.map(\.data) == [Self.text, Self.text, nil])
        #expect(done.output.skipped == SkippedItems())
    }

    @Test func anArchiveWithoutItsEndMarkSaysSo() async throws {
        let source = try rig.file("old.rar", RAR4Writer.archive([(name: "a", data: Self.text)], hasEnd: false))
        #expect(try await rig.extract(source, .rar).output.skipped == SkippedItems([.missingEnd: 1]))
    }

    @Test func aCancelledExtractionStops() async throws {
        let source = try rig.archive("s.zip", .zip, [.file("a", "x"), .file("b", .noise(60_000_000))])
        let (started, signal) = AsyncStream<Void>.makeStream()
        let context = ExecutionContext(progress: ProgressSink(interval: .zero) { _ in signal.yield() })
        let task = Task { try await rig.extract(source, .zip, context: context) }
        for await _ in started { break }
        task.cancel()
        await #expect(throws: JobError.cancelled) { try await task.value }
    }

    // MARK: Passwords

    @Test(arguments: [true, false]) func aLockedZipNeedsItsPassword(isAES: Bool) async throws {
        let source = try rig.archive(
            "s.zip", isAES ? .zipAES(password: "caf\u{E9}") : .zipCrypto(password: "caf\u{E9}"),
            [.file("a.txt", Self.text), .file("b.bin", Self.noise)])
        await #expect(throws: JobError.passwordRequired) { try await rig.extract(source, .zip) }
        let refused = await #expect(throws: JobError.self) {
            try await rig.extract(source, .zip, secrets: JobSecrets(input: JobSecret(utf8: "wrong")))
        }
        #expect(ArchiveRig.refusals(isWeak: !isAES).contains(refused))
        // The other form of the same word: the attempts leave nothing of each other.
        let typed = JobSecrets(input: JobSecret(utf8: "cafe\u{301}"))
        let done = try await rig.extract(source, .zip, secrets: typed)
        #expect(try DiskItem.all(in: done.output.url).map(\.data) == [Self.text, Self.noise])
    }

    @Test func locksZivletCannotOpenSaySo() async throws {
        let archives: [(String, FormatID, Data)] = [
            ("h.rar", .rar, RAR5Writer.encryptedHeaders()),
            ("e.rar", .rar, RAR5Writer.encryptedEntry("a.txt", Self.noise)),
            ("s.zip", .zip, ZipBytes([.strong("a.txt")]).data()), ("a.7z", .sevenZ, SevenZipBytes.encrypted("a")),
        ]
        for (name, format, data) in archives {
            let source = try rig.file(name, data)
            await #expect(throws: JobError.unsupportedEncryption, "\(name)") {
                try await rig.extract(source, format)
            }
        }
    }
}
