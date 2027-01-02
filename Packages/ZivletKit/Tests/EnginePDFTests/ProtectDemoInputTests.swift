import AppKit
import EngineTestSupport
import Foundation
import OCRTestSupport
import PDFKit
import Testing

/// The inputs of the LOCK · UNLOCK demo and the PDF smoke, made here:
/// with `ZIVLET_PDF_DEMO_DUMP=<folder>` it writes `Report.pdf` (two plain pages), `Form.pdf` (a text field and
/// a signature field as PDFKit writes them), `Legacy RC4.pdf` (RC4 at 40 bits) and `Legacy AES.pdf` (AES-128), the
/// last two locked by CoreGraphics with the first line of `<folder>/inputs-secret` as both passwords. That 0600 file
/// is the script's, deleted here once read, so the password is never in argv or the environment. For the PDF tools:
/// `Booklet.pdf` (63 pages), `Photos.pdf` (two pages with a noisy picture each), `Outlined.pdf` (one
/// page, two bookmarks), `Name.pdf` and `Name Too.pdf` (a text field called `name` each), `Fields.pdf` (200 text
/// fields), `Letter.pdf` (two pages of text) and `Scan.pdf` (a page of text, then a picture of two English lines).
@Suite(
    "LOCK · UNLOCK demo inputs",
    .enabled(if: ProcessInfo.processInfo.environment["ZIVLET_PDF_DEMO_DUMP"] != nil))
struct ProtectDemoInputTests {
    @Test func theInputsAreWritten() throws {
        let path = try #require(ProcessInfo.processInfo.environment["ZIVLET_PDF_DEMO_DUMP"])
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        let password = try Self.readSecret(in: folder)
        try EngineTestSupport.PDFFixtures.plain(in: folder, name: "Report.pdf", pages: 2)
        try EngineTestSupport.PDFFixtures.encrypted(
            in: folder, name: "Legacy RC4.pdf", keyLength: 40, user: password, owner: password)
        try EngineTestSupport.PDFFixtures.encrypted(
            in: folder, name: "Legacy AES.pdf", keyLength: 128, user: password, owner: password)
        // The form helper leaves its base page beside the form, so it works in a folder of its own.
        let scratch = folder.appending(path: ".form", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let form = try EngineTestSupport.PDFFixtures.form(in: scratch, name: "Form.pdf")
        try FileManager.default.moveItem(at: form, to: folder.appending(path: "Form.pdf"))
        try Self.writeToolInputs(in: folder, scratch: scratch)
    }

    private static func writeToolInputs(in folder: URL, scratch: URL) throws {
        typealias Fixtures = EngineTestSupport.PDFFixtures
        try Fixtures.plain(in: folder, name: "Booklet.pdf", pages: 63)
        try Fixtures.photos(in: folder, name: "Photos.pdf")
        try Fixtures.outlined(in: folder, name: "Outlined.pdf")
        _ = try Fixtures.namedField(in: folder, name: "Name.pdf", value: "First")
        _ = try Fixtures.namedField(in: folder, name: "Name Too.pdf", value: "Second")
        _ = try Fixtures.textFields(in: folder, name: "Fields.pdf", count: 200)
        _ = try Fixtures.lines(
            in: folder, name: "Letter.pdf",
            ["This letter says hello on its first page.", "It says goodbye to you on its second page."])
        let text = try Fixtures.lines(in: scratch, name: "text.pdf", ["A typed page comes first."])
        let scan = try #require(
            try OCRFixtures.render(into: scratch).first { $0.lastPathComponent.hasPrefix("01_english") })
        let document = try #require(PDFDocument(url: text))
        let scanned = try #require(NSImage(contentsOf: scan).flatMap { PDFPage(image: $0) })
        document.insert(scanned, at: document.pageCount)
        #expect(document.write(to: folder.appending(path: "Scan.pdf")))
    }

    /// The first line of the 0600 file, which is removed whether or not it could be read.
    static func readSecret(in folder: URL) throws -> String {
        let file = folder.appending(path: "inputs-secret")
        defer { try? FileManager.default.removeItem(at: file) }
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect((attributes[.posixPermissions] as? Int) == 0o600)
        let text = try String(contentsOf: file, encoding: .utf8)
        return try #require(text.split(separator: "\n").first.map(String.init))
    }
}
