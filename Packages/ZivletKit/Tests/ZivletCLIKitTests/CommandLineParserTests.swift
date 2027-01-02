import Testing
import ZivletCore

@testable import ZivletCLIKit

private func parse(_ line: String...) throws -> CommandRequest { try CommandLineParser.parse(line) }

private func refusal(_ line: String...) -> UsageError? {
    do {
        _ = try CommandLineParser.parse(line)
        return nil
    } catch {
        return error
    }
}

@Suite("The command line is understood or refused before any file is touched")
struct CommandLineParserTests {
    @Test func convertTakesFilesAndAFormat() throws {
        #expect(
            try parse("convert", "a.heic", "b.png", "--to", "webp")
                == .convert(
                    ["a.heic", "b.png"], to: .webp, OutputOptions()))
    }

    @Test func optionsMayComeFirstAndCarryTheirValueAfterAnEqualsSign() throws {
        let options = OutputOptions(outDir: "out=1", json: true, streamsProgress: true, passwordFromStdin: true)
        #expect(
            try parse(
                "convert", "--to=JPEG", "--json", "--out-dir=out=1", "--progress", "ndjson", "--password-stdin", "a.png"
            )
                == .convert(["a.png"], to: .jpg, options))
    }

    @Test func afterTwoDashesEverythingIsAFileName() throws {
        #expect(
            try parse("convert", "--to", "png", "--", "-a.jpg", "--json")
                == .convert(
                    ["-a.jpg", "--json"], to: .png, OutputOptions()))
    }

    @Test func aNameThatLooksLikeAnOptionIsRefusedWithTheWayToPassIt() {
        let error = refusal("convert", "-a.jpg", "--to", "png")
        #expect(error?.exit == .usage)
        #expect(error?.message == "Unknown option -a. Put -- before file names that begin with a dash.")
    }

    @Test func whatIsGluedToAShortOptionIsNotRepeated() {
        let message = refusal("unlock", "a.pdf", "-phunter2")?.message
        #expect(message == "Unknown option -p. Put -- before file names that begin with a dash.")
    }

    @Test func aLongOptionsValueNeverLeaksIntoTheErrorOfAnUnknownOne() {
        #expect(refusal("lock", "a.pdf", "--password=hunter2")?.message.contains("hunter2") == false)
        #expect(
            refusal("lock", "a.pdf", "--password", "hunter2")?.message
                == "A password can't be an argument, because other programs can read it there. "
                + "Use --password-stdin, or leave it out to be asked.")
    }

    @Test func anUnknownFormatIsNotAUsageMistake() {
        let error = refusal("convert", "a.png", "--to", "xyz")
        #expect(error?.exit == .unsupported)
        #expect(error?.message == "Zivlet doesn't know the format xyz. See zivlet formats.")
    }

    @Test func whatIsMissingIsNamed() {
        #expect(refusal("convert", "a.png")?.message == "Say which format with --to.")
        #expect(refusal("convert", "--to", "png")?.message == "Name at least one file.")
        #expect(refusal("merge", "a.pdf")?.message == "Name at least 2 files.")
        #expect(refusal("info")?.message == "Name one file.")
        #expect(refusal("info", "a", "b")?.message == "Name one file.")
        #expect(refusal("formats", "x")?.message == "This command takes no file names.")
        #expect(refusal("convert", "a", "--to")?.message == "--to needs a value.")
        #expect(refusal("convert", "a", "--to", "png", "--json=yes")?.message == "--json takes no value.")
        #expect(refusal("convert", "a", "--to", "png", "--to", "gif")?.message == "--to is given twice.")
        #expect(refusal("convert", "", "--to", "png")?.message == "A file name is empty.")
        #expect(refusal("frobnicate")?.message == "Unknown command frobnicate. See zivlet --help.")
        #expect(refusal()?.message == "Say what to do. See zivlet --help.")
    }

    @Test func progressHasOneForm() {
        #expect(refusal("convert", "a", "--to", "png", "--progress", "bar")?.message == "--progress takes ndjson.")
    }

    @Test func helpAndVersion() throws {
        #expect(try parse("--help") == .help(nil))
        #expect(try parse("-h") == .help(nil))
        #expect(try parse("help") == .help(nil))
        #expect(try parse("help", "merge") == .help(.merge))
        #expect(try parse("--version") == .version)
        for verb in Verb.allCases {
            #expect(try parse(verb.rawValue, "--help") == .help(verb))
            #expect(try parse(verb.rawValue, "x", "--nonsense", "-h") == .help(verb))
        }
        #expect(refusal("convert", "--", "--help")?.message == "Say which format with --to.")
    }

    @Test func splitTakesOneWayOfSplitting() throws {
        let out = OutputOptions()
        #expect(try parse("split", "a.pdf") == .split(["a.pdf"], .everyPage, out))
        #expect(try parse("split", "a.pdf", "--every", "3") == .split(["a.pdf"], .every(3), out))
        #expect(try parse("split", "a.pdf", "--pages", "1-3,5") == .split(["a.pdf"], .ranges("1-3,5"), out))
        #expect(try parse("split", "a.pdf", "--odd-even") == .split(["a.pdf"], .oddEven, out))
        #expect(refusal("split", "a", "--every", "0")?.message == "--every takes a whole number from 1.")
        #expect(
            refusal("split", "a", "--every", "2", "--odd-even")?.message
                == "Use only one of --every, --pages and --odd-even.")
    }

    @Test func compressTakesALevelOrASize() throws {
        let out = OutputOptions()
        #expect(try parse("compress", "a.pdf") == .compress(["a.pdf"], nil, out))
        #expect(try parse("compress", "a.pdf", "--level", "strong") == .compress(["a.pdf"], .strong, out))
        #expect(
            try parse("compress", "a.pdf", "--fit", "2MB") == .compress(["a.pdf"], .fitUnder(bytes: 2_000_000), out))
        #expect(try parse("compress", "a", "--fit", "300kb") == .compress(["a"], .fitUnder(bytes: 300_000), out))
        #expect(try parse("compress", "a", "--fit", "5000") == .compress(["a"], .fitUnder(bytes: 5_000), out))
        #expect(
            refusal("compress", "a", "--level", "max")?.message
                == "--level takes lossless, light, balanced or strong.")
        let size = "--fit takes a size from 1KB to 512MB, such as 500KB or 2MB."
        for bad in ["0", "-1", "2GB", "9999999999999999999MB", "MB", "1.5MB", "513MB"] {
            #expect(refusal("compress", "a", "--fit=" + bad)?.message == size)
        }
        #expect(
            refusal("compress", "a", "--fit", "1MB", "--level", "light")?.message
                == "Use only one of --level and --fit.")
    }

    @Test func readingCommandsSaveNothingSoTheyHaveNoFolderOption() throws {
        #expect(try parse("text", "a.png") == .text(["a.png"], json: false, passwordFromStdin: false))
        #expect(
            try parse("qr", "a.png", "--json", "--password-stdin")
                == .qr(["a.png"], json: true, passwordFromStdin: true))
        #expect(refusal("text", "a.png", "--out-dir", "x")?.message == "Unknown option --out-dir.")
        #expect(try parse("info", "a.png", "--json") == .info("a.png", json: true))
        #expect(try parse("formats", "--from", "HEIC") == .formats(from: .heic, json: false))
        #expect(try parse("tools", "--for", ".pdf", "--json") == .tools(for: .pdf, json: true))
        #expect(refusal("tools", "--for", "xyz")?.exit == .unsupported)
    }

    @Test func aRefusalNeverShowsControlCharacters() {
        #expect(refusal("\u{1B}[31mred")?.message == "Unknown command \\u{1B}[31mred. See zivlet --help.")
    }
}
