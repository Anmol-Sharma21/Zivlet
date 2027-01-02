import Testing
import ZivletCore

@testable import ZivletCLIKit

@Suite("The command table is the one list of commands")
struct CommandTableTests {
    @Test func everyVerbHasOneRowInOrder() {
        #expect(CommandTable.all.map(\.verb) == Verb.allCases)
    }

    @Test func onlyWhatTheAppCanDoTodayIsThere() {
        #expect(
            CommandTable.all.compactMap(\.tool) == [
                .pdfCombine, .pdfSplit, .shrink, .archiveUnpack, .protect, .protect, .copyText, .qrScan,
            ])
    }

    @Test func theOverviewListsEveryCommandAndTheExitCodes() {
        let help = HelpText.overview()
        for spec in CommandTable.all { #expect(help.contains("  " + spec.verb.rawValue)) }
        #expect(help.contains("130"))
        #expect(help.contains("--version"))
    }

    @Test(arguments: Verb.allCases) func aCommandsHelpListsItsOptionsAndAnExample(_ verb: Verb) {
        let help = HelpText.command(verb)
        #expect(help.hasPrefix("Usage: zivlet " + verb.rawValue))
        for option in CommandTable.spec(verb).options { #expect(help.contains("--" + option.name)) }
        #expect(help.contains("Example:\n  zivlet " + verb.rawValue))
        #expect(help.hasSuffix("\n") && !help.hasSuffix("\n\n"))
    }

    @Test(arguments: Verb.allCases) func everyExampleParses(_ verb: Verb) throws {
        let words = CommandTable.spec(verb).example.split(separator: " ").map(String.init)
        #expect(words.first == "zivlet")
        let request = try CommandLineParser.parse(Array(words.dropFirst()))
        #expect(request != .help(.tools))
    }
}
