import EngineMedia
import EngineTestSupport
import Foundation
import Testing
import WorkerTestSupport
import ZivletCore

@testable import ZivletCLIKit

@Suite("Commands that read and print")
struct ReadingCommandTests {
    @Test func oneFilesTextIsPrintedAsItIs() async throws {
        let rig = try ToolRig(texts: ["Hello\nthere"])
        try rig.png("a.png")
        let result = try await rig.run("text", "a.png")
        #expect(result.exit == .success && result.out == "Hello\nthere\n" && result.err == "")
        #expect(rig.listing == ["a.png"])
    }

    @Test func severalFilesAreHeadedByTheirNames() async throws {
        let rig = try ToolRig(texts: ["One", "Two"])
        try rig.png("a\n.png")
        try rig.png("b.png")
        let result = try await rig.run("text", "a\n.png", "b.png")
        #expect(result.out == "— a\\n.png —\nOne\n\n— b.png —\nTwo\n")
    }

    @Test func aFileThatCannotBeReadDoesNotStopTheOthers() async throws {
        let rig = try ToolRig(texts: ["One"])
        try rig.png("a.png")
        try Data("x".utf8).write(to: rig.work.appending(path: "bad.png"))
        let result = try await rig.run("text", "bad.png", "a.png", "--json")
        #expect(result.exit == .someFailed)
        #expect(
            result.out == #"{"data":{"items":["#
                + #"{"error":"This file couldn't be read. It may be damaged.","input":"bad.png"},"#
                + #"{"input":"a.png","text":"One\n"}]},"ok":false,"schema":1}"# + "\n")
    }

    @Test func aPictureWithoutTextIsNoError() async throws {
        let rig = try ToolRig(texts: [""])
        try rig.png("a.png")
        let result = try await rig.run("text", "a.png")
        #expect(result.exit == .success && result.out == "" && result.err == "a.png: No text found.\n")
    }

    @Test func aLockedPDFIsReadWithItsPassword() async throws {
        let rig = try ToolRig(texts: ["Scanned"])
        _ = try PDFFixtures.encrypted(in: rig.work, name: "l.pdf", keyLength: 128, user: "u", owner: "u", pages: 1)
        let none = try await rig.run("text", "l.pdf")
        #expect(none.exit == .someFailed && none.err == "l.pdf: This PDF is locked.\n")
        let read = try await rig.run("text", "l.pdf", "--password-stdin", stdin: "u\n")
        #expect(read.exit == .success && !read.out.isEmpty, "\(read.err)")
        #expect(try await rig.run("qr", "l.pdf", "--password-stdin", stdin: "u\n").out == "https://example.com\n")
    }

    @Test func codesArePrintedOneALine() async throws {
        let rig = try ToolRig(codes: ["https://example.com/a"])
        try rig.png("a.png")
        #expect(try await rig.run("qr", "a.png").out == "https://example.com/a\n")
        let json = try await rig.run("qr", "a.png", "--json")
        #expect(
            json.out == #"{"data":{"items":[{"codes":[{"payload":"https://example.com/a","symbology":"qr"}],"#
                + #""input":"a.png"}]},"ok":true,"schema":1}"# + "\n")
    }

    @Test func aCancelStopsAReadingJob() async throws {
        let rig = try ToolRig(delay: .seconds(20))
        try rig.png("a.png")
        let started = ContinuousClock.now
        let running = Task { try await rig.run("text", "a.png") }
        try await Task.sleep(for: .milliseconds(200))
        rig.cancellation.cancel()
        #expect(try await running.value.exit == .cancelled)
        #expect(ContinuousClock.now - started < .seconds(10))
    }

    @Test func infoOfAPicture() async throws {
        let rig = try ToolRig()
        try rig.png("a.png", width: 64, height: 48)
        let result = try await rig.run("info", "a.png", "--json")
        #expect(result.exit == .success, "\(result.out)")
        #expect(result.out.contains(#""format":"png","height":48,"input":"a.png","width":64}"#), "\(result.out)")
        #expect(try await rig.run("info", "a.png").out.contains("Size in pixels: 64 x 48\n"))
        #expect(rig.listing == ["a.png"])
    }

    @Test func infoOfAPDFAndOfALockedOne() async throws {
        let rig = try ToolRig()
        _ = try PDFFixtures.plain(in: rig.work, name: "p.pdf", pages: 3)
        _ = try PDFFixtures.encrypted(in: rig.work, name: "l.pdf", keyLength: 128, user: "u", owner: "o")
        let plain = try await rig.run("info", "p.pdf", "--json")
        #expect(plain.out.contains(#""locked":false,"pages":3"#), "\(plain.out)")
        let locked = try await rig.run("info", "l.pdf", "--json")
        #expect(locked.exit == .success && locked.out.contains(#""locked":true"#), "\(locked.out)")
    }

    @Test func infoOfASound() async throws {
        let sound = MediaInfo(
            formatName: "wav", durationMicros: 1_500_000,
            streams: [StreamInfo(index: 0, kind: .audio, codec: "pcm_s16le", sampleRate: 44_100, channels: 2)])
        let rig = try ToolRig(media: .success(sound))
        try (Data("RIFF".utf8) + Data([0, 0, 0, 0]) + Data("WAVEfmt ".utf8)).write(
            to: rig.work.appending(path: "a.wav"))
        let result = try await rig.run("info", "a.wav", "--json")
        #expect(result.out.contains(#""duration":1.5"#), "\(result.out)")
        #expect(
            result.out.contains(#""streams":[{"channels":2,"codec":"pcm_s16le","kind":"audio","sampleRate":44100}]"#))
        #expect(try await rig.run("info", "a.wav").out.contains("Length: 1.5 seconds\n"))
    }

    @Test func infoOfWhatIsNotThereOrUnknown() async throws {
        let rig = try ToolRig()
        #expect(try await rig.run("info", "no.png").err == "no.png: There is no such file.\n")
        try Data("x".utf8).write(to: rig.work.appending(path: "a.xyz"))
        let unknown = try await rig.run("info", "a.xyz")
        #expect(unknown.exit == .unsupported && unknown.err == "a.xyz: Zivlet doesn't recognise this kind of file.\n")
    }

    @Test func formatsListOnlyWhatRunsHere() async throws {
        let rig = try ToolRig()
        let heic = try await rig.run("formats", "--from", "heic", "--json")
        #expect(heic.exit == .success)
        #expect(heic.out.hasPrefix(#"{"data":{"formats":[{"from":"heic","to":["#) && heic.out.contains(#""jpg""#))
        #expect(!heic.out.contains("docx"))
        let none = try await rig.run("formats", "--from", "docx")
        #expect(none.exit == .unsupported && none.err == "zivlet: Zivlet can't convert DOCX files.\n")
        #expect(try await rig.run("formats").out.contains("heic "))
        #expect(rig.transport.openCount == 0)
    }

    @Test func toolsListWhatExistsAndNothingElse() async throws {
        let rig = try ToolRig()
        let all = try await rig.run("tools")
        #expect(
            all.out.split(separator: "\n").map { $0.split(separator: " ")[0] }
                == ["merge", "split", "compress", "extract", "lock", "unlock", "text", "qr"])
        let word = try await rig.run("tools", "--for", "docx", "--json")
        #expect(word.out.contains(#""name":"lock""#) && !word.out.contains(#""name":"merge""#))
        let sound = try await rig.run("tools", "--for", "mp3")
        #expect(sound.out.hasPrefix("lock ") && sound.out.hasSuffix(" (any)\n"), "\(sound.out)")
        #expect(sound.out.split(separator: "\n").count == 1, "LOCK puts any file in a ZIP.")
        let tar = try await rig.run("tools", "--for", "tar")
        #expect(tar.out.split(separator: "\n").map { $0.split(separator: " ")[0] } == ["extract", "lock"])
    }

    @Test func helpVersionAndAMistake() async throws {
        let rig = try ToolRig()
        #expect(try await rig.run("--version").out == "zivlet 1.2.3 (45)\n")
        let help = try await rig.run("merge", "--help")
        #expect(help.exit == .success && help.out == HelpText.command(.merge) && help.err == "")
        let mistake = try await rig.run("convert", "a.png")
        #expect(mistake.exit == .usage && mistake.out == "")
        #expect(mistake.err == "zivlet: Say which format with --to.\nSee zivlet convert --help.\n")
        let format = try await rig.run("convert", "a.png", "--to", "xyz", "--json")
        #expect(format.exit == .unsupported && format.err.hasPrefix("zivlet: "))
        #expect(
            format.out.hasPrefix(#"{"data":{"error":""#) && format.out.hasSuffix(#""},"ok":false,"schema":1}"# + "\n"))
        // After "--" it is the name of a file.
        #expect(try await rig.run("convert", "--", "--json").out == "")
        _ = try rig.png("a.png")
        let late = try await rig.run("convert", "a.png", "--to", "jpg", "--out-dir", "none", "--json")
        #expect(late.exit == .usage && late.out.contains(#""ok":false"#), "\(late)")
    }
}
