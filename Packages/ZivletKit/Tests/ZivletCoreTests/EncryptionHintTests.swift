import Foundation
import Testing

@testable import ZivletCore

@Suite("Is this file locked? A hint from its first and last bytes")
struct EncryptionHintTests {
    private func hint(_ format: FormatID, _ file: [UInt8]) -> EncryptionHint {
        guard let window = EncryptionHint.window(for: format) else { return .unknown }
        return EncryptionHint.read(
            format, head: Array(file.prefix(window.head)), tail: Array(file.suffix(window.tail)),
            size: Int64(file.count))
    }

    // MARK: ZIP

    private static func le(_ value: Int, _ bytes: Int) -> [UInt8] {
        (0..<bytes).map { UInt8(value >> ($0 * 8) & 0xFF) }
    }

    /// A ZIP of stored entries; `flags` is each entry's general-purpose field, `data` each entry's size.
    private func zip(_ flags: [Int], data: Int = 4, comment: String = "", prefix: [UInt8] = []) -> [UInt8] {
        var file = prefix
        var central: [UInt8] = []
        for (index, flag) in flags.enumerated() {
            let name = Array("file\(index)".utf8)
            let common = Self.le(20, 2) + Self.le(flag, 2) + Self.le(0, 10) + Self.le(data, 4) + Self.le(data, 4)
            central +=
                [0x50, 0x4B, 1, 2] + Self.le(20, 2) + common + Self.le(name.count, 2) + Self.le(0, 12)
                + Self.le(file.count, 4) + name
            file +=
                [0x50, 0x4B, 3, 4] + common + Self.le(name.count, 2) + Self.le(0, 2) + name
                + Array(repeating: 7, count: data)
        }
        let end =
            [0x50, 0x4B, 5, 6] + Self.le(0, 4) + Self.le(flags.count, 2) + Self.le(flags.count, 2)
            + Self.le(central.count, 4) + Self.le(file.count, 4) + Self.le(comment.utf8.count, 2)
        return file + central + end + Array(comment.utf8)
    }

    @Test func aZIPIsLockedWhenAnyEntryIs() {
        #expect(hint(.zip, zip([0, 0])) == .plain)
        #expect(hint(.zip, zip([0x800, 0x808])) == .plain, "UTF-8 names and a data descriptor are not a lock")
        #expect(hint(.zip, zip([1])) == .encrypted)
        #expect(hint(.zip, zip([0, 0, 1])) == .encrypted)
        #expect(hint(.zip, zip([0x809, 0])) == .encrypted)
        #expect(hint(.zip, zip([])) == .plain)
        #expect(hint(.zip, zip([0, 1], comment: "made by PK\u{5}\u{6} someone")) == .encrypted)
        #expect(hint(.zip, zip([0, 0], prefix: Array(repeating: 9, count: 100))) == .plain, "self-extracting")
        #expect(hint(.zip, zip([0, 1], data: 200_000)) == .encrypted)
    }

    @Test func aZIPWhoseListDoesNotFitIsOnlyKnownWhenItsFirstEntryIsLocked() {
        #expect(hint(.zip, zip(Array(repeating: 0, count: 3_000))) == .unknown)
        #expect(hint(.zip, zip([1] + Array(repeating: 0, count: 3_000))) == .encrypted)
    }

    @Test func aBrokenZIPIsUnknownNeverAGuess() {
        let whole = zip([0, 0])
        for length in 0..<whole.count { #expect(hint(.zip, Array(whole.prefix(length))) == .unknown, "\(length)") }
        for index in whole.indices {
            for value in [UInt8(0), 0x7F, 0xFF] {
                var broken = whole
                broken[index] = value
                _ = hint(.zip, broken)  // Any answer, but no trap.
            }
        }
        #expect(hint(.zip, Array(repeating: 0xFF, count: 70_000)) == .unknown)
        #expect(hint(.zip, []) == .unknown)
    }

    // MARK: PDF

    /// A PDF with a classic table, or with its table in a stream object.
    private func pdf(trailer: String, stream: Bool = false, body: Int = 200, after: String = "") -> [UInt8] {
        let front = Array(("%PDF-1.7\n" + String(repeating: "x", count: body) + "\n").utf8)
        let table =
            stream
            ? "7 0 obj\n<</Type/XRef/Size 8\(trailer)/Length 4>>\nstream\n\u{1}\u{2}\u{3}\u{4}\nendstream\nendobj\n"
            : "xref\n0 1\n0000000000 65535 f \ntrailer\n<</Size 8/Root 1 0 R\(trailer)>>\n"
        return front + Array((table + "startxref\n\(front.count)\n%%EOF\n" + after).utf8)
    }

    @Test(arguments: [false, true])
    func aPDFIsLockedWhenItsTrailerSaysSo(stream: Bool) {
        #expect(hint(.pdf, pdf(trailer: "", stream: stream)) == .plain)
        #expect(hint(.pdf, pdf(trailer: "/Encrypt 5 0 R", stream: stream)) == .encrypted)
        #expect(hint(.pdf, pdf(trailer: "/Encrypt<</V 4>>", stream: stream)) == .encrypted)
        #expect(hint(.pdf, pdf(trailer: "/Encrypt\n5 0 R", stream: stream, body: 300_000)) == .encrypted)
        #expect(hint(.pdf, pdf(trailer: "", stream: stream, body: 300_000)) == .plain)
        #expect(hint(.pdf, pdf(trailer: "/EncryptMetadata false", stream: stream)) == .plain)
        #expect(hint(.pdf, pdf(trailer: "", stream: stream, after: "\n\n")) == .plain)
    }

    /// The words "/Encrypt" on a page, or in an older part of the file, are not a lock.
    @Test func onlyTheLastTrailerCounts() {
        let page = Array("%PDF-1.7\n(about /Encrypt ) Tj\n".utf8)
        let table = "xref\n0 1\n0000000000 65535 f \ntrailer\n<</Size 8>>\nstartxref\n\(page.count)\n%%EOF\n"
        #expect(hint(.pdf, page + Array(table.utf8)) == .plain)
    }

    /// A linearized file's last trailer is at its start, out of the window.
    @Test func aTrailerOutOfSightIsUnknown() {
        let far = Array(String(repeating: "x", count: 100_000).utf8) + Array("\nstartxref\n17\n%%EOF\n".utf8)
        #expect(hint(.pdf, far) == .unknown)
        for tail in [
            "", "startxref", "startxref\n", "startxref\nabc\n", "startxref\n99999999999999999999999\n",
            "startxref\n-5\n", "startxref\n3\n%%EOF", "startxref\n0\n%%EOF",
        ] {
            #expect(hint(.pdf, Array(tail.utf8)) == .unknown, "\(tail)")
        }
    }

    // MARK: Office

    @Test(arguments: [FormatID.docx, .xlsx, .pptx])
    func aLockedOfficeFileIsACompoundFile(format: FormatID) {
        #expect(hint(format, [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1, 0, 0]) == .encrypted)
        #expect(hint(format, zip([0])) == .plain)
        #expect(hint(format, [0xD0, 0xCF, 0x11]) == .unknown && hint(format, Array("text".utf8)) == .unknown)
    }

    @Test func noWindowIsLargerThanTheBudgetAndOtherFormatsHaveNone() {
        for format in FormatID.allCases {
            let window = EncryptionHint.window(for: format)
            #expect((window != nil) == [.pdf, .zip, .docx, .xlsx, .pptx].contains(format))
            if let window { #expect(window.head + window.tail <= 65_536) }
        }
        #expect(EncryptionHint.read(.png, head: [1], tail: [1], size: 1) == .unknown)
    }
}
