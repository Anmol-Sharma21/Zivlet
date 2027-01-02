import ArchiveTestSupport
import EngineTestSupport
import Foundation
import Synchronization
import TestSupport
import Testing
import ZivletCore

@testable import ZivletCLIKit
@testable import ZivletRuntime

@Suite("Archives in the tool, through the app's runtime and a loopback worker")
struct ArchiveCommandTests {
    private let rig: ToolRig

    init() throws { rig = try ToolRig() }

    private func archive(_ name: String, _ format: ArchiveWriter.Format, _ entries: [TestEntry]) throws {
        _ = try ArchiveWriter.write(format, entries, to: rig.work.appending(path: name))
    }

    private func file(_ name: String, _ data: Data) throws {
        let url = rig.work.appending(path: name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    private func text(_ path: String) -> String? {
        try? String(contentsOf: rig.work.appending(path: path), encoding: .utf8)
    }

    private func contents(_ name: String, _ password: String) throws -> [String: Data] {
        try SystemLibarchive.read(rig.work.appending(path: name), password: password)
    }

    // MARK: Extract

    @Test func anArchiveBecomesAFolderBesideIt() async throws {
        try archive("a.tar", .tar(), [.file("one.txt", "1"), .file("two.txt", "2")])
        let result = try await rig.run("extract", "a.tar")
        #expect(
            result.exit == .success && result.out == rig.path("a Extracted") + "\n" && result.err == "", "\(result)")
        #expect(text("a Extracted/one.txt") == "1" && text("a Extracted/two.txt") == "2")
        #expect(rig.listing == ["a Extracted", "a.tar"] && rig.records.all().isEmpty)
    }

    @Test func itGoesIntoTheFolderAskedFor() async throws {
        try archive("a.zip", .zip, [.file("one.txt", "1"), .file("two.txt", "2")])
        try FileManager.default.createDirectory(at: rig.work.appending(path: "out"), withIntermediateDirectories: false)
        let result = try await rig.run("extract", "a.zip", "--out-dir", "out")
        #expect(result.out == rig.path("out/a Extracted") + "\n" && text("out/a Extracted/two.txt") == "2", "\(result)")
        #expect(rig.listing == ["a.zip", "out"])
    }

    /// What is missing from the folder is never only in the folder.
    @Test func whatWasLeftOutIsToldOnStderrAndInJSON() async throws {
        try archive("a.tar", .tar(), [.file("one.txt", "1"), .file("two.txt", "2"), .symlink("l", to: "/one.txt")])
        let note = "1 item was left out: 1 link."
        let plain = try await rig.run("extract", "a.tar")
        #expect(plain.exit == .success && plain.err == "a.tar: \(note)\n", "\(plain)")
        let json = try await rig.run("extract", "a.tar", "--json")
        #expect(json.out.contains(#""notes":["\#(note)"]"#) && json.out.contains(#""files":2"#), "\(json.out)")
        #expect(json.err == "" && json.out.contains(#""mayBeIncomplete":true"#))
        try archive("w.tar", .tar(), [.file("one.txt", "1"), .file("._one.txt", "m")])
        let whole = try await rig.run("extract", "w.tar", "--json")
        #expect(whole.exit == .success && !whole.out.contains("mayBeIncomplete"), "\(whole.out)")
    }

    @Test func whatCouldNotBeCheckedIsTold() async throws {
        let whole = try ArchiveWriter.write(
            .tar(), [.file("one.txt", "1"), .file("two.txt", "2")], to: rig.dir.url.appending(path: "w.tar"))
        // Without the zeros that end it: two entries of a header and a block each.
        try file("a.tar", try Data(contentsOf: whole).prefix(4 * 512))
        let result = try await rig.run("extract", "a.tar")
        #expect(result.exit == .success)
        #expect(result.err == "a.tar: The archive has no end mark, so it may be incomplete.\n", "\(result)")
    }

    @Test(arguments: [true, false]) func aLockedZIPIsAskedAbout(isWeak: Bool) async throws {
        try archive(
            "l.zip", isWeak ? .zipCrypto(password: "u") : .zipAES(password: "u"),
            [.file("one.txt", "1"), .file("two.txt", "2")])
        let asked = ScriptedPassword(["u"])
        let result = try await rig.run("extract", "l.zip", terminal: asked)
        #expect(result.exit == .success && text("l Extracted/one.txt") == "1", "\(result)")
        #expect(asked.prompts.withLock { $0 } == ["Password for l.zip: "])
        #expect(result.err == (isWeak ? "l.zip: \(SaveCommand.weakZIP)\n" : ""))
        let wrong = try await rig.run("extract", "l.zip", "--password-stdin", stdin: "nope\n")
        // ZipCrypto lets 1 wrong password in 256 through its check; then the file's checksum finds out.
        let damaged = JobErrorCopy.copy(for: .unsupportedInput(.damagedOrOtherPassword)).message
        let reasons = ["That password didn't work."] + (isWeak ? [damaged] : [])
        #expect(wrong.exit == .someFailed && reasons.map { "l.zip: \($0)\n" }.contains(wrong.err), "\(wrong)")
        let none = try await rig.run("extract", "l.zip")
        #expect(none.exit == .someFailed && none.err == "l.zip: This file needs its password.\n", "\(none)")
    }

    /// The first is saved by then, and what was left out of it is not in its folder.
    @Test(arguments: [true, false]) func aCancelAtAPasswordStillTellsWhatWasSaved(isJSON: Bool) async throws {
        try archive("a.tar", .tar(), [.file("one.txt", "1"), .file("two.txt", "2"), .symlink("l", to: "/one.txt")])
        try archive("w.zip", .zipCrypto(password: "u"), [.file("one.txt", "1")])
        try archive("x.zip", .zipAES(password: "u"), [.file("one.txt", "1")])
        let asked = ScriptedPassword(["u"])
        let result = try await rig.run(
            ["extract", "a.tar", "w.zip", "x.zip"] + (isJSON ? ["--json"] : []), terminal: asked)
        #expect(result.exit == .cancelled, "\(result)")
        let told = isJSON ? result.out : result.out + result.err
        #expect(told.contains(rig.path("a Extracted")) && told.contains("1 item was left out: 1 link."), "\(result)")
        #expect(!told.contains("needs its password") && told.contains("Cancelled.") == isJSON, "\(result)")
    }

    @Test func thePartsOfASetAreOneArchive() async throws {
        let noise = Data.noise(3_000)
        for (index, part) in RAR5Writer.volumes("big.bin", noise, count: 3).enumerated() {
            try file("s.part\(index + 1).rar", part)
        }
        let parts = rig.listing
        let missing = try await rig.run("extract", parts[0])
        #expect(missing.exit == .someFailed && missing.err.hasPrefix("s.part1.rar: "), "\(missing)")
        let result = try await rig.run(["extract", "--json"] + parts.reversed())
        #expect(result.exit == .success && result.out.components(separatedBy: #""output""#).count == 2, "\(result)")
        #expect(result.out.contains(#""inputs":["s.part1.rar","#))
        #expect(rig.listing.count == parts.count + 1)
    }

    @Test func aPartThatCannotBeUsedIsTheReasonTold() async throws {
        for (index, part) in RAR5Writer.volumes("big.bin", Data.noise(3_000), count: 3).enumerated() {
            try file("s.part\(index + 1).rar", index == 1 ? Data() : part)
        }
        let result = try await rig.run(["extract"] + rig.listing)
        #expect(result.exit == .someFailed && result.err.hasPrefix("s.part1.rar: "), "\(result)")
    }

    @Test func onlyArchivesAreExtracted() async throws {
        try rig.png("a.png")
        let result = try await rig.run("extract", "a.png")
        #expect(
            result.exit == .unsupported && result.err == "a.png: zivlet extract takes archives only.\n", "\(result)")
        try file("b.zip", Data("not a ZIP".utf8))
        let fake = try await rig.run("extract", "b.zip")
        #expect(fake.exit != .success && fake.out == "" && fake.err.hasPrefix("b.zip: "), "\(fake)")
    }

    // MARK: Convert and unlock

    @Test func aLockedZIPIsAskedAboutWhenItIsConverted() async throws {
        try archive("l.zip", .zipAES(password: "u"), [.file("one.txt", "1")])
        let asked = ScriptedPassword(["u"])
        let result = try await rig.run("convert", "l.zip", "--to", "tar", terminal: asked)
        #expect(result.exit == .success && result.out == rig.path("l.tar") + "\n", "\(result)")
        #expect(asked.prompts.withLock { $0 } == ["Password for l.zip: "])
    }

    @Test func aConversionSaysWhatItLeftOut() async throws {
        try archive("a.tar", .tar(), [.file("one.txt", "1"), .node("pipe", S_IFIFO)])
        let result = try await rig.run("convert", "a.tar", "--to", "zip")
        #expect(result.exit == .success && result.err.hasPrefix("a.tar: 1 item was left out: "), "\(result)")
    }

    @Test func aZIPIsLockedAsItIsAndUnlocked() async throws {
        try archive("a.zip", .zip, [.file("one.txt", "1")])
        let locked = try await rig.run("lock", "a.zip", "--password-stdin", stdin: "s3cret\n")
        #expect(locked.exit == .success && locked.out == rig.path("a Locked.zip") + "\n", "\(locked)")
        #expect(try contents("a Locked.zip", "s3cret") == ["one.txt": Data("1".utf8)])
        let open = try await rig.run("unlock", "a Locked.zip", "--password-stdin", stdin: "s3cret\n")
        #expect(open.exit == .success && open.err == "", "\(open)")
    }

    // MARK: Lock anything

    @Test func anyFilesAndFoldersBecomeOneLockedZIP() async throws {
        try file("notes.txt", Data("n".utf8))
        try file("Photos/a.txt", Data("p".utf8))
        let result = try await rig.run("lock", "notes.txt", "Photos", "--password-stdin", stdin: "s3cret\n")
        #expect(result.exit == .success && result.out == rig.path("2 Files Locked.zip") + "\n", "\(result)")
        let read = try contents("2 Files Locked.zip", "s3cret")
        #expect(read["notes.txt"] == Data("n".utf8) && read["Photos/a.txt"] == Data("p".utf8))
        #expect(!(result.out + result.err).contains("s3cret") && rig.records.all().isEmpty)
    }

    /// The PDF has a lock of its own, but not the other file.
    @Test func aMixtureGoesIntoOneZIP() async throws {
        _ = try PDFFixtures.plain(in: rig.work, name: "r.pdf")
        try file("notes.txt", Data("n".utf8))
        let result = try await rig.run("lock", "r.pdf", "notes.txt", "--json", "--password-stdin", stdin: "s3cret\n")
        #expect(result.exit == .success && result.out.contains(#""inputs":["r.pdf","notes.txt"]"#), "\(result)")
        #expect(rig.listing == ["2 Files Locked.zip", "notes.txt", "r.pdf"])
    }

    @Test func oneZIPForEachWhenAskedFor() async throws {
        try file("a.txt", Data("a".utf8))
        try file("b.txt", Data("b".utf8))
        let result = try await rig.run("lock", "a.txt", "b.txt", "--zip-each", "--password-stdin", stdin: "s3cret\n")
        #expect(result.exit == .success && result.out.split(separator: "\n").count == 2, "\(result)")
        #expect(rig.listing.filter { $0.hasSuffix(".zip") }.count == 2)
    }

    /// PDFs keep their format, as in the app, unless a ZIP is asked for.
    @Test func aPDFGoesIntoAZIPOnlyWhenAskedFor() async throws {
        _ = try PDFFixtures.plain(in: rig.work, name: "r.pdf")
        try FileManager.default.createDirectory(at: rig.work.appending(path: "out"), withIntermediateDirectories: false)
        let result = try await rig.run(
            "lock", "r.pdf", "--zip", "--out-dir", "out", "--json", "--password-stdin", stdin: "s3cret\n")
        #expect(result.exit == .success && result.out.contains(#""input":"r.pdf""#), "\(result)")
        #expect(rig.listing == ["out", "r.pdf"])
        let made = try FileManager.default.contentsOfDirectory(atPath: rig.path("out"))
        #expect(made.count == 1 && made[0].hasSuffix(".zip"))
    }

    /// An archive that lacks one of them would be worse than none.
    @Test func oneThatIsMissingStopsTheWholeZIP() async throws {
        try file("a.txt", Data("a".utf8))
        let result = try await rig.run("lock", "a.txt", "no.txt", "--password-stdin", stdin: "s3cret\n")
        #expect(result.exit == .someFailed && result.err == "no.txt: There is no such file.\n", "\(result)")
        #expect(rig.listing == ["a.txt"])
        let each = try await rig.run("lock", "a.txt", "no.txt", "--zip-each", "--password-stdin", stdin: "s3cret\n")
        #expect(each.exit == .someFailed && each.out.split(separator: "\n").count == 1, "\(each)")
    }

    @Test func whatALockedFolderLacksIsTold() async throws {
        try file("Photos/a.txt", Data("p".utf8))
        #expect(mkfifo(rig.path("Photos/pipe"), 0o600) == 0)
        let result = try await rig.run("lock", "Photos", "--json", "--password-stdin", stdin: "s3cret\n")
        #expect(result.exit == .success && result.out.contains("1 item was left out: "), "\(result)")
    }

    @Test func tooManyAtOnceIsAMistake() async throws {
        let names = (0...500).map { "f\($0).txt" }
        for name in names { try file(name, Data()) }
        let result = try await rig.run(["lock", "--password-stdin"] + names, stdin: "s3cret\n")
        #expect(result.exit == .usage && result.err.contains("up to 500 items at a time"), "\(result)")
        #expect(!rig.listing.contains { $0.hasSuffix(".zip") })
    }

    @Test func zipAndZipEachExcludeEachOther() async throws {
        let result = try await rig.run("lock", "a.txt", "--zip", "--zip-each")
        #expect(result.exit == .usage && result.err.hasPrefix("zivlet: Use only one of --zip and --zip-each."))
    }

    // MARK: Info

    @Test func infoSaysWhetherAZIPIsLockedAndHow() async throws {
        try archive("p.zip", .zip, [.file("one.txt", "1")])
        try archive("s.zip", .zipAES(password: "u"), [.file("one.txt", "1")])
        try archive("w.zip", .zipCrypto(password: "u"), [.file("one.txt", "1")])
        #expect(try await rig.run("info", "p.zip").out.contains("Needs a password: no"))
        let strong = try await rig.run("info", "s.zip").out
        #expect(strong.contains("Needs a password: yes") && !strong.contains("ZipCrypto"), "\(strong)")
        #expect(try await rig.run("info", "w.zip").out.contains("ZipCrypto (weak)"))
        #expect(try await rig.run("info", "w.zip", "--json").out.contains(#""weakEncryption":true"#))
    }
}
