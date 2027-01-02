import EngineTestSupport
import Foundation
import ImageIO
import Testing
import ZivletCore

/// The PDF the matrix converts, made when it runs, and what each target must hold of it.
enum PDFPairChecks {
    /// Long enough for each page's text to count as usable, so the matrix never waits for recognition.
    static let lines = (1...3).map { "The matrix reads the text of page \($0)" }

    static func source(in folder: URL) throws -> URL {
        try PDFFixtures.lines(in: folder, name: "three-pages.pdf", lines)
    }

    static func verify(_ output: URL, target: FormatID) throws {
        switch target {
        case .jpg, .png: try verifyPictures(output, target: target)
        case .txt: try verifyText(output, separator: "\n\n")
        case .md: try verifyText(output, separator: "\n\n---\n\n")
        default: Issue.record("no rule for PDF → \(target.rawValue)")
        }
    }

    private static func verifyPictures(_ folder: URL, target: FormatID) throws {
        let label = FormatRegistry.standard.format(target).wheelLabel
        #expect(folder.lastPathComponent == "three-pages \(label) Pages")
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        #expect(names == (1...3).map { "Page 00\($0).\(target.rawValue)" })
        for name in names {
            let facts = try ImageFacts.read(folder.appending(path: name))
            #expect(facts.width == 2550 && facts.height == 3300 && facts.hasAlpha == (target == .png))
        }
    }

    private static func verifyText(_ file: URL, separator: String) throws {
        #expect(try String(contentsOf: file, encoding: .utf8) == lines.joined(separator: separator) + "\n")
    }
}
