import Testing

@testable import ZivletCLIKit

@Suite("Names and contents cannot drive the terminal")
struct TerminalTextTests {
    @Test func controlCharactersInANameAreSpelledOut() {
        #expect(TerminalText.name("a\nb") == "a\\nb")
        #expect(TerminalText.name("a\u{1B}[2Jb\u{7}\u{7F}\u{9B}") == "a\\u{1B}[2Jb\\u{7}\\u{7F}\\u{9B}")
        #expect(TerminalText.name("a\r\tb") == "a\\r\\tb")
    }

    @Test func directionMarksAndLineSeparatorsAreSpelledOut() {
        #expect(TerminalText.name("a\u{202E}gpj.exe") == "a\\u{202E}gpj.exe")
        #expect(TerminalText.name("a\u{2028}b\u{2066}") == "a\\u{2028}b\\u{2066}")
    }

    @Test func ordinaryNamesStayAsTheyAre() {
        for name in ["photo.png", "हिन्दी.pdf", "👩‍👩‍👧.png", "a\\b", "नमस्ते दुनिया", "café"] {
            #expect(TerminalText.name(name) == name)
        }
    }

    @Test func contentKeepsItsLinesAndTabs() {
        #expect(TerminalText.content("one\n\ttwo\u{1B}]0;x\u{7}\r\n") == "one\n\ttwo\\u{1B}]0;x\\u{7}\\r\n")
    }
}
