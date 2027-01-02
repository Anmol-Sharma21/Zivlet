import Testing

@testable import EnginePDF

/// How a PDF's text is laid out in a file.
@Suite("The text of PDF pages as TXT and Markdown")
struct TextLayoutTests {
    @Test func plainPagesAreJoinedByABlankLine() {
        #expect(PDFTextLayout.plain(["a  \r\nb\r", "", " \n ", "c\t"]) == "a\nb\n\nc\n")
    }

    @Test func markdownPagesAreJoinedByARule() {
        #expect(PDFTextLayout.markdown(["a\nb", " ", "c"]) == "a\nb\n\n---\n\nc\n")
    }

    @Test func pagesWithoutTextGiveNothing() {
        #expect(PDFTextLayout.plain(["", " \n"]).isEmpty && PDFTextLayout.markdown([]).isEmpty)
    }

    @Test(arguments: [
        ("# a", ##"\# a"##), ("1. x", #"1\. x"#), ("12) x", #"12\) x"#), ("a*b_c", #"a\*b\_c"#), ("<b>", #"\<b>"#),
        ("`x`", #"\`x\`"#), ("- item", #"\- item"#), ("+ item", #"\+ item"#), ("> said", #"\> said"#),
        ("===", #"\==="#), ("| a | b", #"\| a | b"#), ("~~~", #"\~~~"#), (#"C:\dir"#, #"C:\\dir"#),
        ("[a](b)", #"\[a](b)"#), ("&lt;", #"\&lt;"#), ("---", #"\---"#),
    ])
    func whatMarkdownWouldReadAsMarkupIsEscaped(text: String, expected: String) {
        #expect(PDFTextLayout.markdown([text]) == expected + "\n")
    }

    @Test(arguments: ["1.5 kg", "a - b", "a # b", "AT&T", "2026", "x > y", "नमस्ते 1.", "a. b"])
    func ordinaryTextStaysAsItIs(text: String) {
        #expect(PDFTextLayout.markdown([text]) == text + "\n")
    }

    /// Four spaces before a line would make a code block of it, in which an escape is shown as it is.
    @Test func anIndentedLineIsNotCode() {
        #expect(PDFTextLayout.markdown(["a\n\n     # b"]) == "a\n\n\\# b\n")
        #expect(PDFTextLayout.plain(["a\n\n     # b"]) == "a\n\n     # b\n")
    }
}
