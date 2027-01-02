import EngineVision
import Foundation

/// The text of a PDF's pages as one file. Pages without text are left out; no text at all is an empty string.
enum PDFTextLayout {
    private static let pageBreak = "\n\n---\n\n"

    static func plain(_ pages: [String]) -> String { joined(pages.map(TextAssembly.clean), by: "\n\n") }

    /// The same text when it is shown: what Markdown would take for markup is escaped.
    static func markdown(_ pages: [String]) -> String {
        joined(pages.map { escaped(TextAssembly.clean($0)) }, by: pageBreak)
    }

    private static func joined(_ pages: [String], by separator: String) -> String {
        let found = pages.filter { !$0.isEmpty }
        return found.isEmpty ? "" : found.joined(separator: separator) + "\n"
    }

    private static func escaped(_ page: String) -> String {
        page.split(separator: "\n", omittingEmptySubsequences: false).map(escapedLine).joined(separator: "\n")
    }

    /// The characters that mean something anywhere, then what only means something at the start of a line. Spaces
    /// before a line go: four of them would make it code.
    private static func escapedLine(_ line: Substring) -> String {
        let text = String(line.drop { $0 == " " || $0 == "\t" })
            .replacing(/[\\`*_\[<]|&(?=#?[A-Za-z0-9]+;)/) { "\\" + $0.output }
        if let first = text.first, "#>-+=|~".contains(first) { return "\\" + text }
        return text.replacing(/^([0-9]{1,9})([.)])(?=\s|$)/) { "\($0.output.1)\\\($0.output.2)" }
    }
}
