import EngineTestSupport
import Foundation
import PDFKit
import Synchronization
import TestSupport
import Testing
import ZivletCore

@testable import ZivletCLIKit
@testable import ZivletRuntime

@Suite("Commands that save files, through the app's runtime and a loopback worker")
struct SavingCommandTests {
    @Test func aPictureIsConvertedBesideTheOriginalAndItsPathIsPrinted() async throws {
        let rig = try ToolRig()
        let original = try Data(contentsOf: try rig.png("a.png"))
        let result = try await rig.run("convert", "a.png", "--to", "jpg")
        #expect(result.exit == .success && result.out == rig.path("a.jpg") + "\n")
        #expect(rig.listing == ["a.jpg", "a.png"])
        #expect(try Data(contentsOf: rig.work.appending(path: "a.png")) == original)
        #expect(rig.records.all().isEmpty)
    }

    @Test func nothingIsEverOverwritten() async throws {
        let rig = try ToolRig()
        try rig.png("a.png")
        try Data("mine".utf8).write(to: rig.work.appending(path: "a.jpg"))
        let result = try await rig.run("convert", "a.png", "--to", "jpg")
        #expect(result.exit == .success && result.out == rig.path("a 2.jpg") + "\n")
        #expect(try String(contentsOf: rig.work.appending(path: "a.jpg"), encoding: .utf8) == "mine")
    }

    @Test func jsonIsOneDocumentInTheOrderTyped() async throws {
        let rig = try ToolRig()
        try rig.png("a.png")
        try Data("not a picture".utf8).write(to: rig.work.appending(path: "bad.png"))
        let result = try await rig.run("convert", "bad.png", "no.png", "a.png", "--to", "jpg", "--json")
        #expect(result.exit == .someFailed && result.err == "")
        let bytes = try #require(
            try FileManager.default.attributesOfItem(atPath: rig.path("a.jpg"))[.size] as? Int64)
        #expect(
            result.out == #"{"data":{"items":["#
                + #"{"error":"This file's contents don't match its extension.","input":"bad.png"},"#
                + #"{"error":"There is no such file.","input":"no.png"},"#
                + #"{"bytes":\#(bytes),"input":"a.png","output":"\#(rig.path("a.jpg"))"}"#
                + #"]},"ok":false,"schema":1}"# + "\n")
    }

    @Test func aFailureIsToldOnStderrWithTheAppsSentence() async throws {
        let rig = try ToolRig()
        try Data("not a picture".utf8).write(to: rig.work.appending(path: "bad.png"))
        let result = try await rig.run("convert", "bad.png", "--to", "jpg")
        #expect(result.exit == .someFailed && result.out == "")
        #expect(result.err == "bad.png: This file's contents don't match its extension.\n")
        #expect(rig.listing == ["bad.png"])
    }

    @Test func aPairZivletCannotConvertHasItsOwnExitCode() async throws {
        let rig = try ToolRig()
        try rig.png("a.png")
        let result = try await rig.run("convert", "a.png", "--to", "mp3")
        #expect(result.exit == .unsupported && result.err == "a.png: Zivlet can't convert PNG files to MP3.\n")
    }

    @Test func withoutTheWorkerNothingIsOpenedHere() async throws {
        let rig = try ToolRig(hasWorker: false)
        try rig.png("a.png")
        let result = try await rig.run("convert", "a.png", "--to", "jpg")
        #expect(result.exit == .someFailed && result.err == "a.png: Zivlet's converter isn't available.\n")
        #expect(rig.listing == ["a.png"])
    }

    @Test func theOutputFolderIsUsedAndMustBeThere() async throws {
        let rig = try ToolRig()
        try rig.png("a.png")
        try FileManager.default.createDirectory(
            at: rig.work.appending(path: "out"), withIntermediateDirectories: false)
        let result = try await rig.run("convert", "a.png", "--to", "jpg", "--out-dir", "out")
        #expect(result.exit == .success && result.out == rig.path("out/a.jpg") + "\n")
        let gone = try await rig.run("convert", "a.png", "--to", "jpg", "--out-dir", "gone")
        #expect(gone.exit == .usage && gone.err == "zivlet: There is no folder gone.\n")
        #expect(rig.listing == ["a.png", "out"])
    }

    @Test func oddNamesWorkAndNeverReachTheTerminalRaw() async throws {
        let rig = try ToolRig()
        try rig.png("-a.png")
        try rig.png("two\nlines\u{1B}[31m.png")
        let result = try await rig.run("convert", "--to", "jpg", "--", "-a.png", "two\nlines\u{1B}[31m.png")
        #expect(result.exit == .success, "\(result.err)")
        #expect(rig.listing == ["-a.jpg", "-a.png", "two\nlines\u{1B}[31m.png", "two-lines-[31m.jpg"])
        try Data("x".utf8).write(to: rig.work.appending(path: "bad\u{1B}[31m.png"))
        let bad = try await rig.run("convert", "bad\u{1B}[31m.png", "--to", "jpg")
        #expect(bad.err.hasPrefix("bad\\u{1B}[31m.png: ") && !bad.err.contains("\u{1B}"))
    }

    @Test func theSameFileTwiceIsConvertedOnce() async throws {
        let rig = try ToolRig()
        try rig.png("a.png")
        let result = try await rig.run("convert", "a.png", "./a.png", "--to", "jpg")
        #expect(result.exit == .success && rig.listing == ["a.jpg", "a.png"])
    }

    @Test func progressIsOneJSONObjectALineAndEndsAtOne() async throws {
        let rig = try ToolRig()
        try rig.png("a.png")
        let result = try await rig.run("convert", "a.png", "--to", "jpg", "--json", "--progress", "ndjson")
        let lines = result.err.split(separator: "\n")
        #expect(lines.last == #"{"event":"progress","fraction":1,"input":"a.png"}"#)
        #expect(lines.allSatisfy { $0.hasPrefix(#"{"event":"progress","fraction":"#) })
    }

    @Test func aPDFIsLockedThenUnlockedWithThePasswordFromStdin() async throws {
        let rig = try ToolRig()
        _ = try PDFFixtures.plain(in: rig.work, name: "r.pdf")
        let locked = try await rig.run("lock", "r.pdf", "--password-stdin", stdin: "s3cret\n")
        #expect(locked.exit == .success && locked.out == rig.path("r Locked.pdf") + "\n", "\(locked.err)")
        #expect(PDFDocument(url: rig.work.appending(path: "r Locked.pdf"))?.isLocked == true)
        let wrong = try await rig.run("unlock", "r Locked.pdf", "--password-stdin", stdin: "nope\n")
        #expect(wrong.exit == .someFailed && wrong.err == "r Locked.pdf: That password didn't work.\n")
        let none = try await rig.run("unlock", "r Locked.pdf")
        #expect(none.exit == .someFailed && none.err == "r Locked.pdf: This file needs its password.\n", "\(none)")
        let open = try await rig.run("unlock", "r Locked.pdf", "--password-stdin", "--json", stdin: "s3cret\n")
        #expect(open.exit == .success, "\(open) \(rig.listing)")
        let unlocked = try #require(rig.listing.first { $0.contains("Unlocked") })
        #expect(PDFDocument(url: rig.work.appending(path: unlocked))?.isLocked == false)
        for result in [locked, wrong, none, open] {
            #expect(!(result.out + result.err).contains("s3cret") && !(result.out + result.err).contains("nope"))
        }
    }

    @Test func lockAsksTwiceOnTheTerminalAndBothMustMatch() async throws {
        let rig = try ToolRig()
        _ = try PDFFixtures.plain(in: rig.work, name: "r.pdf")
        let typo = try await rig.run("lock", "r.pdf", terminal: ScriptedPassword(["one", "two"]))
        #expect(typo.exit == .usage && typo.err == "zivlet: The two passwords are not the same.\n")
        #expect(rig.listing == ["r.pdf"])
        let asked = ScriptedPassword(["one", "one"])
        #expect(try await rig.run("lock", "r.pdf", terminal: asked).exit == .success)
        #expect(asked.prompts.withLock { $0 } == ["New password: ", "The same again: "])
        let nowhere = try await rig.run("lock", "r.pdf")
        #expect(nowhere.exit == .usage)
        #expect(nowhere.err == "zivlet: There is no terminal to ask for the password on. Use --password-stdin.\n")
        let empty = try await rig.run("lock", "r.pdf", "--password-stdin", stdin: "\n")
        #expect(empty.exit == .usage && empty.err == "zivlet: The password is empty.\n")
    }

    @Test func aLockedFileInAnyCommandIsAskedForByName() async throws {
        let rig = try ToolRig()
        _ = try PDFFixtures.encrypted(in: rig.work, name: "l.pdf", keyLength: 128, user: "u", owner: "o")
        _ = try PDFFixtures.plain(in: rig.work, name: "p.pdf")
        let asked = ScriptedPassword(["u"])
        let split = try await rig.run("split", "p.pdf", "l.pdf", terminal: asked)
        #expect(asked.prompts.withLock { $0 } == ["Password for l.pdf: "], "\(split.err)")
        let stopped = try await rig.run("convert", "l.pdf", "--to", "png", terminal: ScriptedPassword([]))
        #expect(stopped.exit == .cancelled)
    }

    @Test func pdfsAreMergedInOrder() async throws {
        let rig = try ToolRig()
        _ = try PDFFixtures.plain(in: rig.work, name: "a.pdf", pages: 1)
        _ = try PDFFixtures.encrypted(in: rig.work, name: "b.pdf", keyLength: 128, user: "u", owner: "u")
        let none = try await rig.run("merge", "a.pdf", "b.pdf")
        #expect(none.exit == .someFailed && none.err == "b.pdf: This file needs its password.\n", "\(none.err)")
        let asked = ScriptedPassword(["u"])
        let result = try await rig.run("merge", "a.pdf", "b.pdf", "--json", terminal: asked)
        #expect(result.exit == .success, "\(result.out)")
        #expect(result.out.contains(#""inputs":["a.pdf","b.pdf"],"#), "\(result.out)")
        #expect(asked.prompts.withLock { $0 } == ["Password for b.pdf: "])
        let made = rig.listing.filter { !["a.pdf", "b.pdf"].contains($0) }
        #expect(made.count == 1)
        #expect(PDFDocument(url: rig.work.appending(path: made.first ?? ""))?.pageCount == 3)
    }

    @Test func aMergeWithAFileThatIsNoPDFRunsNothingAndNamesIt() async throws {
        let rig = try ToolRig()
        _ = try PDFFixtures.plain(in: rig.work, name: "a.pdf")
        try rig.png("b.png")
        let result = try await rig.run("merge", "a.pdf", "b.png")
        #expect(result.exit != .success && result.out == "" && rig.listing == ["a.pdf", "b.png"])
        #expect(result.err.hasPrefix("b.png: "))
        let missing = try await rig.run("merge", "a.pdf", "no.pdf")
        #expect(missing.err == "no.pdf: There is no such file.\n" && rig.listing == ["a.pdf", "b.png"])
    }

    @Test func aPDFIsSplitIntoAFolder() async throws {
        let rig = try ToolRig()
        _ = try PDFFixtures.plain(in: rig.work, name: "a.pdf", pages: 3)
        let result = try await rig.run("split", "a.pdf", "--pages", "1,2-3", "--json")
        #expect(result.exit == .success && result.out.contains(#""files":2"#), "\(result.out)")
        let bad = try await rig.run("split", "a.pdf", "--pages", "9")
        #expect(bad.exit == .someFailed && bad.err == "a.pdf: The pages you typed don't fit this PDF.\n")
    }

    @Test func aPDFThatCannotGetSmallerIsNoError() async throws {
        let rig = try ToolRig()
        _ = try PDFFixtures.plain(in: rig.work, name: "a.pdf")
        let once = try await rig.run("compress", "a.pdf", "--level", "lossless")
        let name = once.out.isEmpty ? "a.pdf" : URL(filePath: String(once.out.dropLast())).lastPathComponent
        let again = try await rig.run("compress", name, "--level", "lossless", "--json")
        #expect(again.exit == .success && again.out.contains(#""unchanged":true"#), "\(again.out)")
        #expect(try await rig.run("compress", "a.pdf").exit == .success)
    }

    @Test func compressTellsWhatItDidToFieldsItCouldNotSeeBehindAPassword() async throws {
        let rig = try ToolRig()
        _ = try PDFFixtures.form(in: rig.work, name: "f.pdf")
        let plain = try await rig.run("compress", "f.pdf")
        #expect(!plain.err.contains("may no longer work"), "\(plain)")
        #expect(try await rig.run("lock", "f.pdf", "--password-stdin", stdin: "u\n").exit == .success)
        let locked = try await rig.run("compress", "f Locked.pdf", "--password-stdin", stdin: "u\n")
        #expect(locked.exit == .success && locked.err.contains("may no longer work"), "\(locked)")
        let help = try await rig.run("compress", "--help").out
        #expect(help.contains("A locked PDF can't be checked first, so it gets balanced."))
    }

    /// A script may look at the folder as soon as the tool has ended.
    @Test func aCancelWaitsForAJobThatTakesLongToStop() async throws {
        let engine = ScriptedEngine(execution: .lingerAfterCancel(.seconds(2)))
        let rig = try ToolRig(engines: [engine])
        try rig.png("a.png")
        let running = Task { try await rig.run("convert", "a.png", "--to", "jpg") }
        await engine.reachedExecute.wait()
        #expect(rig.listing.count == 2, "The staging is there while the job runs.")
        rig.cancellation.cancel()
        #expect(try await running.value.exit == .cancelled)
        #expect(rig.listing == ["a.png"] && rig.records.all().isEmpty)
    }

    @Test func whatACancelCouldNotRemoveIsTold() async throws {
        let engine = ScriptedEngine(execution: .waitUntilCancelled)
        let rig = try ToolRig(engines: [engine])
        try rig.png("a.png")
        let running = Task { try await rig.run("convert", "a.png", "--to", "jpg") }
        await engine.reachedExecute.wait()
        let hidden = try #require(rig.listing.first { $0.hasPrefix(".zivlet-") })
        let folder = rig.work.appending(path: hidden)
        let stuck = try StuckFolder(in: folder)
        defer {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
                try? StuckFolder(at: folder.appending(path: name)).release()
            }
        }
        rig.cancellation.cancel()
        let result = try await running.value
        #expect(
            result.exit == .cancelled && result.err.contains(hidden),
            "\(result) \(rig.listing) \((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])")
        #expect(result.err.contains("hidden folder") && FileManager.default.fileExists(atPath: stuck.url.path))
    }

    @Test func aCancelLeavesNothingBehind() async throws {
        let rig = try ToolRig()
        for index in 0..<6 { try rig.png("\(index).png", width: 3000, height: 2000) }
        let before = rig.listing
        let running = Task {
            try await rig.run("convert", "0.png", "1.png", "2.png", "3.png", "4.png", "5.png", "--to", "webp")
        }
        for _ in 0..<2000 where !rig.listing.contains(where: { $0.hasPrefix(".zivlet-") }) {
            try await Task.sleep(for: .milliseconds(1))
        }
        rig.cancellation.cancel()
        let result = try await running.value
        #expect(result.exit == .cancelled)
        #expect(!rig.listing.contains { $0.hasPrefix(".zivlet-") } && rig.records.all().isEmpty)
        #expect(Set(before).isSubset(of: Set(rig.listing)) && rig.listing.count < before.count * 2)
    }
}
