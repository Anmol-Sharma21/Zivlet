import ArchiveTestSupport
import Darwin
import Foundation
import Synchronization
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import EngineArchive

@Suite struct ArchiveConversionTests {
    private static let pairs: [(FormatID, FormatID)] = [
        (.zip, .tar), (.zip, .gz), (.tar, .zip), (.tar, .gz), (.gz, .zip), (.gz, .tar), (.rar, .zip), (.rar, .tar),
        (.rar, .gz),
    ]
    private static let noise = Data.noise(300_000)
    private static let text = Data(String(repeating: "Zivlet keeps every line. ", count: 9_000).utf8)

    private let rig: ArchiveRig

    init() throws { rig = try ArchiveRig() }

    /// A folder with text in it, an empty folder, an empty file and bytes that do not shrink.
    private func sample(_ format: FormatID) throws -> URL {
        if format == .rar {
            return try rig.file(
                "s.rar",
                RAR5Writer.archive([
                    .init("d", isFolder: true), .init("d/a.txt", Self.text), .init("empty", isFolder: true),
                    .init("none"), .init("b.bin", Self.noise),
                ]))
        }
        let writer: ArchiveWriter.Format = format == .zip ? .zip : .tar(filter: format == .gz ? "gzip" : nil)
        return try rig.archive(
            "s.\(format.rawValue)", writer,
            [
                .folder("d"), .file("d/a.txt", Self.text), .folder("empty"), .file("none", Data()),
                .file("b.bin", Self.noise),
            ])
    }

    @Test(arguments: pairs) func everyPairKeepsWhatIsInTheArchive(from: FormatID, to: FormatID) async throws {
        let done = try await rig.convert(try sample(from), from, to: to)
        let entries = try readAll(done.output.url, as: to)
        #expect(entries.map(\.path) == ["d/", "d/a.txt", "empty/", "none", "b.bin"])
        #expect(entries.map(\.kind) == [.folder, .file, .folder, .file, .file])
        #expect(entries.map(\.data) == [Data(), Self.text, Data(), Data(), Self.noise])
        #expect(entries.allSatisfy { $0.modified == 1_700_000_000 && !$0.isEncrypted })
        #expect(entries.map(\.mode) == [0o755, 0o644, 0o755, 0o644, 0o644])
        #expect(done.output.format == to && done.output.skipped == nil && done.plan.notes.isEmpty)
        let size = try FileManager.default.attributesOfItem(atPath: done.output.url.path)[.size] as? Int64
        #expect(done.output.byteCount == size)
    }

    @Test func itHandlesTheNinePairsAndNoOther() async {
        let handled = ConversionCatalog.standard.pairs.filter(rig.engine.handles)
        #expect(Set(handled) == Set(Self.pairs.map { ConversionPair(source: $0.0, target: $0.1) }))
        #expect(await rig.engine.availability(of: ConversionPair(source: .zip, target: .tar)).isAvailable)
    }

    @Test(arguments: [FormatID.zip, .tar])
    func oneCompressedFileBecomesAnEntryNamedAfterIt(target: FormatID) async throws {
        let source = try rig.archive("caf\u{E9} log.gz", .raw(filter: "gzip"), [.file("x", Self.text)])
        let entries = try readAll(try await rig.convert(source, .gz, to: target).output.url, as: target)
        #expect(entries.map(\.path) == ["caf\u{E9} log"] && entries.map(\.data) == [Self.text])
    }

    /// Packed files are stored; text is deflated.
    @Test func aZipStoresWhatDoesNotShrink() async throws {
        let source = try rig.archive(
            "s.tar", .tar(), [.file("a.txt", Self.text), .file("b.bin", Self.noise), .file("p.jpg", Self.text)])
        let zip = try ZipDirectory(try await rig.convert(source, .tar, to: .zip).output.url)
        #expect(zip.entries.map(\.method) == [8, 0, 0])
    }

    /// Links stay links when they stay inside; one that leads out, or through another link and out, is left out.
    @Test(arguments: [FormatID.zip, .gz]) func linksInsideStayAndOthersAreCounted(target: FormatID) async throws {
        let source = try rig.archive(
            "s.tar", .tar(),
            [
                .file("d/e/a.txt"), .symlink("d/e/ok", to: "a.txt"), .symlink("d/e/up", to: "../../d"),
                .symlink("d/e/out", to: "../../../etc"), .symlink("abs", to: "/etc/passwd"),
                .symlink("d/e/hop", to: "up/../../../etc"), .symlink("empty", to: "."),
            ])
        let done = try await rig.convert(source, .tar, to: target)
        let links = try readAll(done.output.url, as: target).filter { $0.kind == .symlink }
        #expect(links.map(\.path) == ["d/e/ok", "d/e/up", "empty"] && links.map(\.link) == ["a.txt", "../../d", "."])
        #expect(done.output.skipped == SkippedItems([.link: 3]))
    }

    /// A ZIP has no hardlinks, so each becomes a file of its own, with the contents of the first.
    @Test func hardlinksBecomeFilesInAZipAndStayInATar() async throws {
        let source = try rig.archive(
            "s.tar", .tar(),
            [
                .file("a", Self.text), .hardlink("b", to: "a"), .file("c", "other"), .hardlink("d", to: "b"),
                .hardlink("e", to: "c"), .hardlink("x", to: "nowhere"),
            ])
        let zip = try await rig.convert(source, .tar, to: .zip)
        let files = Dictionary(
            uniqueKeysWithValues: try readAll(zip.output.url, as: .zip).map { ($0.path, $0.data) })
        let other = Data("other".utf8)
        #expect(files == ["a": Self.text, "b": Self.text, "c": other, "d": Self.text, "e": other])
        #expect(zip.output.skipped == SkippedItems([.link: 1]))
        let tar = try readAll(try await rig.convert(source, .tar, to: .gz).output.url, as: .gz)
        #expect(tar.filter { $0.kind == .hardlink }.map(\.link) == ["a", "b", "c"])
    }

    @Test func ownersAndSpecialBitsAreNotCarriedOver() async throws {
        let source = try rig.archive("s.tar", .tar(), [.file("run", "x", mode: 0o6755), .folder("t", mode: 0o1775)])
        let output = try await rig.convert(source, .tar, to: .gz).output.url
        #expect(try readAll(output, as: .gz).map(\.mode) == [0o755, 0o775])
        let plain = try rig.archive("p.zip", .zip, [.file("a")])
        let tar = try Data(contentsOf: try await rig.convert(plain, .zip, to: .tar).output.url)
        #expect(tar.range(of: Data("somebody".utf8)) == nil && tar.range(of: Data("0000765".utf8)) == nil)
    }

    @Test func macMetadataIsLeftOutAndCounted() async throws {
        let source = try rig.archive("s.zip", .zip, [.file("a"), .file("__MACOSX/._a"), .file("._alone")])
        let done = try await rig.convert(source, .zip, to: .tar)
        #expect(try readAll(done.output.url, as: .tar).map(\.path) == ["a"])
        #expect(done.output.skipped == SkippedItems([.companion: 1, .metadata: 1]))
    }

    @Test func anArchiveWithNothingToKeepHasItsOwnAnswer() async throws {
        let links = try rig.archive("l.tar", .tar(), [.symlink("a", to: "/etc")])
        await #expect(throws: JobError.nothingToExtract(SkippedItems([.link: 1]))) {
            try await rig.convert(links, .tar, to: .zip)
        }
        let empty = try rig.file("e.zip", ZipBytes([]).data())
        await #expect(throws: JobError.unsupportedInput(.archiveDamaged)) {
            try await rig.convert(empty, .zip, to: .tar)
        }
    }

    @Test(arguments: [true, false]) func aLockedZipNeedsItsPassword(isAES: Bool) async throws {
        let password = "zv-" + UUID().uuidString
        let source = try rig.archive(
            "s.zip", isAES ? .zipAES(password: password) : .zipCrypto(password: password),
            [.file("a.txt", Self.text), .file("b.bin", Self.noise)])
        await #expect(throws: JobError.passwordRequired) { try await rig.convert(source, .zip, to: .tar) }
        let refused = await #expect(throws: JobError.self) {
            try await rig.convert(source, .zip, to: .tar, secrets: JobSecrets(input: JobSecret(utf8: "wrong")))
        }
        #expect(ArchiveRig.refusals(isWeak: !isAES).contains(refused))
        let done = try await rig.convert(
            source, .zip, to: .tar, secrets: JobSecrets(input: JobSecret(utf8: password)))
        #expect(try readAll(done.output.url, as: .tar).map(\.data) == [Self.text, Self.noise])
        #expect(done.plan.notes == [.passwordRemoved])
    }

    /// While it runs, what was locked is on the disk nowhere but in the output.
    @Test func nothingDecryptedLiesBesideTheOutput() async throws {
        let source = try rig.archive("s.zip", .zipAES(password: "abc"), [.file("b.bin", .noise(8_000_000))])
        let seen = Mutex<Set<String>>([])
        let folder = rig.dir.url
        let progress = ProgressSink { _ in
            let names = FileManager.default.enumerator(atPath: folder.path)?.compactMap { $0 as? String } ?? []
            seen.withLock { $0.formUnion(names.map { ($0 as NSString).lastPathComponent }) }
        }
        let done = try await rig.convert(
            source, .zip, to: .tar, secrets: JobSecrets(input: JobSecret(utf8: "abc")),
            context: ExecutionContext(progress: progress))
        let staging = done.output.url.deletingLastPathComponent().lastPathComponent
        #expect(seen.withLock { $0 } == ["s.zip", staging, "staged.tar"])
    }

    @Test func aPasswordNobodyNeededIsNotMentioned() async throws {
        let source = try rig.archive("s.zip", .zip, [.file("a.txt")])
        let done = try await rig.convert(
            source, .zip, to: .tar, secrets: JobSecrets(input: JobSecret(utf8: "spare")))
        #expect(done.plan.notes.isEmpty)
    }

    @Test func aFullDiskStopsTheJob() async throws {
        await #expect(throws: JobError.diskFull) {
            try await rig.convert(
                try sample(.zip), .zip, to: .tar, context: ExecutionContext(outputByteLimit: 100_000))
        }
    }

    @Test func aCancelledJobStops() async throws {
        let source = try sample(.zip)
        let task = Task {
            try await rig.convert(
                source, .zip, to: .tar,
                context: ExecutionContext(
                    progress: ProgressSink(interval: .zero) { _ in withUnsafeCurrentTask { $0?.cancel() } }))
        }
        task.cancel()
        await #expect(throws: JobError.cancelled) { try await task.value }
    }

    @Test func verifyRefusesAnOutputThatWasChanged() async throws {
        let done = try await rig.convert(try sample(.tar), .tar, to: .zip)
        var bytes = try Data(contentsOf: done.output.url)
        bytes[bytes.count / 2] ^= 0xFF
        try bytes.write(to: done.output.url)
        await #expect(throws: JobError.verificationFailed(ArchiveEngine.verifyMessage)) {
            try await rig.engine.verify(done.output, plan: done.plan)
        }
    }

    /// A link put where the staged file was is not written through.
    @Test func theStagedFileIsNeverFollowed() async throws {
        let source = try sample(.zip)
        let victim = try rig.dir.file("victim.txt", "mine")
        let folder = try rig.dir.folder(".zivlet-x")
        let staged = folder.appending(path: "staged.tar")
        try FileManager.default.createSymbolicLink(at: staged, withDestinationURL: victim)
        let job = JobID()
        let request = try JobRequest(
            id: job, input: InputItem(url: source, format: .zip, byteCount: 1), operation: .convert(.tar),
            destination: rig.dir.url)
        let plan = try await rig.engine.prepare(request, workspace: JobWorkspace(job: job, stagedFile: staged))
        await #expect(throws: JobError.verificationFailed(StagedFile.replacedMessage)) {
            try await rig.engine.execute(plan, context: ExecutionContext())
        }
        #expect(try String(contentsOf: victim, encoding: .utf8) == "mine")
    }
}
