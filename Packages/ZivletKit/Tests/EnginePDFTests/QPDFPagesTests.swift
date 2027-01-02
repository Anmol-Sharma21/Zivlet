import CZivletPDF
import EngineTestSupport
import Foundation
import PDFKit
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import EnginePDF

/// Merge, split, optimise and write-like in the shim, on PDFs made here.
@Suite("qpdf's page tools through the shim")
struct QPDFPagesTests {
    private let user = "u-" + UUID().uuidString
    private let owner = "o-" + UUID().uuidString

    private static let aes128 = PDFEncryption.standard(
        revision: 4, version: 4, streams: .aes128, strings: .aes128, files: .aes128)

    private func input(_ url: URL, _ password: String? = nil) -> QPDFPagesBridge.Input {
        QPDFPagesBridge.Input(url: url, password: password.map(JobSecret.init(utf8:)))
    }

    private func names(in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    private func bytes(_ url: URL) throws -> Int { try Data(contentsOf: url).count }

    private func locked(_ dir: URL, pages: Int = 2) throws -> URL {
        try PDFFixtures.encrypted(in: dir, keyLength: 128, user: user, owner: owner, pages: pages)
    }

    private func check(_ url: URL, password: String? = nil) throws {
        _ = try QPDFDocumentReader.check(url, password: password.map(JobSecret.init(utf8:)))
    }

    // MARK: Merge

    @Test func aMergeHoldsEveryPageInOrder() throws {
        let dir = try TempDir()
        let parts = try (1...3).map { try PDFFixtures.plain(in: dir.url, name: "\($0).pdf", pages: $0 + 1) }
        let output = dir.url.appending(path: "merged.pdf")

        try QPDFPagesBridge.merge(parts.map { input($0) }, to: output)

        try check(output)
        let document = try #require(PDFDocument(url: output))
        let texts = (0..<document.pageCount).compactMap { document.page(at: $0)?.string }
        #expect(document.pageCount == 9 && texts.count == 9)
        #expect(texts[1].contains("page 2 of 2") && texts[2].contains("page 1 of 3") && texts[8].contains("4 of 4"))
    }

    @Test func fieldsWithOneNameStayTwoFields() throws {
        let dir = try TempDir()
        let first = try PDFFixtures.namedField(in: dir.url, name: "a.pdf", value: "first")
        let second = try PDFFixtures.namedField(in: dir.url, name: "b.pdf", value: "second")
        let output = dir.url.appending(path: "merged.pdf")

        try QPDFPagesBridge.merge([input(first), input(second)], to: output)

        #expect(try PDFInspector.inspect(output, password: nil).fieldCount == 2)
        let document = try #require(PDFDocument(url: output))
        let widgets = (0..<2).compactMap { document.page(at: $0) }.flatMap(\.annotations)
        #expect(widgets.map(\.fieldName) == ["name", "name+1"])
        #expect(widgets.map(\.widgetStringValue) == ["first", "second"])
    }

    @Test func theFirstFilesBookmarksAreKept() throws {
        let dir = try TempDir()
        let outlined = try PDFFixtures.outlined(in: dir.url)
        let plain = try PDFFixtures.plain(in: dir.url)
        #expect(try PDFInspector.inspect(outlined, password: nil).outlineCount == 3)
        #expect(try PDFInspector.inspect(plain, password: nil).outlineCount == 0)

        let (kept, dropped) = (dir.url.appending(path: "kept.pdf"), dir.url.appending(path: "dropped.pdf"))
        try QPDFPagesBridge.merge([input(outlined), input(plain)], to: kept)
        try QPDFPagesBridge.merge([input(plain), input(outlined)], to: dropped)

        #expect(try PDFInspector.inspect(kept, password: nil).outlineCount == 3)
        #expect(try PDFInspector.inspect(dropped, password: nil).outlineCount == 0)
    }

    /// A merge is never locked, wherever the locked input stands.
    @Test(arguments: [true, false])
    func aMergeWithALockedInputIsUnlocked(lockedFirst: Bool) throws {
        let dir = try TempDir()
        let secret = input(try locked(dir.url), user)
        let plain = input(try PDFFixtures.plain(in: dir.url))
        let output = dir.url.appending(path: "merged.pdf")

        try QPDFPagesBridge.merge(lockedFirst ? [secret, plain] : [plain, secret], to: output)

        try expectUnlocked(output, pages: 4)
    }

    @Test func aMergeOfARestrictedR6FileOpenedByItsOwnerIsUnlocked() throws {
        let dir = try TempDir()
        let restricted = R6Permissions(extract: false, modifyOther: false, printing: .low)
        let first = try r6File(in: dir.url, user: user, owner: owner, permissions: restricted)
        let output = dir.url.appending(path: "merged.pdf")

        try QPDFPagesBridge.merge(
            [input(first, owner), input(try PDFFixtures.plain(in: dir.url)), input(first, owner)], to: output)

        try expectUnlocked(output, pages: 6)
    }

    private func expectUnlocked(_ output: URL, pages: Int) throws {
        let info = try PDFInspector.inspect(output, password: nil)
        #expect(info.encryption == .none && info.pageCount == pages && info.permissions == .all)
        let data = try Data(contentsOf: output)
        #expect(data.range(of: Data("/Encrypt".utf8)) == nil)
        for password in [user, owner] { #expect(data.range(of: Data(password.utf8)) == nil) }
        let document = try #require(PDFDocument(url: output))
        #expect(!document.isEncrypted && !document.isLocked)
        #expect(document.page(at: 0)?.string?.contains("Zivlet test page") == true)
    }

    @Test(arguments: [0, 1])
    func aWrongPasswordMergesNothing(place: Int) throws {
        let dir = try TempDir()
        let secret = input(try locked(dir.url), "not " + user)
        let plain = input(try PDFFixtures.plain(in: dir.url))
        let output = dir.url.appending(path: "merged.pdf")

        #expect(throws: PDFEngineError.wrongPassword) {
            try QPDFPagesBridge.merge(place == 0 ? [secret, plain] : [plain, secret], to: output)
        }
        #expect(!FileManager.default.fileExists(atPath: output.path))
    }

    @Test func aMergeNeverReplacesAFileNotEvenItsOwnInput() throws {
        let dir = try TempDir()
        let plain = try PDFFixtures.plain(in: dir.url)
        let before = try Data(contentsOf: plain)
        #expect(throws: PDFEngineError.outputExists) {
            try QPDFPagesBridge.merge([input(plain), input(plain)], to: plain)
        }
        #expect(try Data(contentsOf: plain) == before)
    }

    @Test func aMergeOverThePageLimitIsRefused() throws {
        let dir = try TempDir()
        let plain = try PDFFixtures.plain(in: dir.url, pages: 3)
        let output = dir.url.appending(path: "merged.pdf")
        #expect(throws: PDFEngineError.limit) {
            try QPDFPagesBridge.merge([input(plain), input(plain)], limits: QPDFLimits(maxPages: 5), to: output)
        }
        #expect(!FileManager.default.fileExists(atPath: output.path))
        try QPDFPagesBridge.merge([input(plain), input(plain)], limits: QPDFLimits(maxPages: 6), to: output)
        #expect(try PDFInspector.inspect(output, password: nil).pageCount == 6)
    }

    @Test func aHundredLockedFilesMerge() throws {
        let dir = try TempDir()
        let inputs = try (0..<PDFLimits.maxMergeInputs).map { index in
            let password = "\(index) \(user)"
            let url = try PDFFixtures.encrypted(
                in: dir.url, name: "\(index).pdf", keyLength: 128, user: password, owner: owner, pages: 1)
            return input(url, password)
        }
        let output = dir.url.appending(path: "merged.pdf")
        try QPDFPagesBridge.merge(inputs, to: output)
        try expectUnlocked(output, pages: 100)
    }

    // MARK: Split

    private func parts(_ pages: [[Int]], in folder: URL) -> [QPDFPagesBridge.Part] {
        pages.enumerated().map { .init(pages: $1, output: folder.appending(path: "\($0 + 1).pdf")) }
    }

    @Test func aSplitWritesEachPartWithItsPages() throws {
        let dir = try TempDir()
        let source = try PDFFixtures.plain(in: dir.url, pages: 63)
        let pages = try SplitParts.make(.every(4), pageCount: 63).map(\.pages)
        let parts = parts(pages, in: try dir.folder("out"))

        try QPDFPagesBridge.split(input(source), into: parts)

        let counts = try parts.map { try PDFInspector.inspect($0.output, password: nil).pageCount }
        #expect(counts == Array(repeating: 4, count: 15) + [3])
        #expect(PDFDocument(url: parts[15].output)?.page(at: 2)?.string?.contains("page 63 of 63") == true)
        for part in parts { try check(part.output) }
    }

    @Test func aPartMayRunBackwards() throws {
        let dir = try TempDir()
        let parts = parts([[3, 2, 1]], in: try dir.folder("out"))
        try QPDFPagesBridge.split(input(try PDFFixtures.plain(in: dir.url, pages: 3)), into: parts)
        #expect(PDFDocument(url: parts[0].output)?.page(at: 0)?.string?.contains("page 3 of 3") == true)
    }

    @Test func partsKeepTheEncryptionAndPermissions() throws {
        let dir = try TempDir()
        let restricted = R6Permissions(extract: false, modifyOther: false, printing: .low)
        let source = try r6File(in: dir.url, user: user, owner: owner, permissions: restricted)
        let original = try PDFInspector.inspect(source, password: JobSecret(utf8: user))
        let parts = parts([[1], [2]], in: try dir.folder("out"))

        try QPDFPagesBridge.split(input(source, owner), into: parts)

        for part in parts {
            let info = try PDFInspector.inspect(part.output, password: JobSecret(utf8: user))
            #expect(info.encryption == original.encryption && info.permissions == original.permissions)
            #expect(info.pageCount == 1 && !info.opensWithoutPassword && info.matched == .user)
            #expect(try PDFInspector.inspect(part.output, password: JobSecret(utf8: owner)).matched.includesOwner)
            try check(part.output, password: user)
        }
    }

    @Test func aFormsFieldsStayWithTheirPage() throws {
        let dir = try TempDir()
        let form = dir.url.appending(path: "form.pdf")
        let named = try PDFFixtures.namedField(in: dir.url, name: "named.pdf")
        try QPDFPagesBridge.merge([input(named), input(try PDFFixtures.plain(in: dir.url)), input(named)], to: form)
        let parts = parts([[1], [2], [4]], in: try dir.folder("out"))

        try QPDFPagesBridge.split(input(form), into: parts)

        #expect(try parts.map { try PDFInspector.inspect($0.output, password: nil).fieldCount } == [1, 0, 1])
    }

    @Test func aPartThatIsInTheWayStopsTheSplitAndLeavesOnlyIt() throws {
        let dir = try TempDir()
        let folder = try dir.folder("out")
        let parts = parts((1...6).map { [$0] }, in: folder)
        try Data("mine".utf8).write(to: parts[4].output)

        #expect(throws: PDFEngineError.outputExists) {
            try QPDFPagesBridge.split(input(try PDFFixtures.plain(in: dir.url, pages: 6)), into: parts)
        }

        #expect(try names(in: folder) == ["5.pdf"])
        #expect(try Data(contentsOf: parts[4].output) == Data("mine".utf8))
    }

    @Test(arguments: [[[1], [3]], [[1], [0]], [[1], []], []])
    func aPageThePDFDoesNotHaveWritesNothing(pages: [[Int]]) throws {
        let dir = try TempDir()
        let folder = try dir.folder("out")
        #expect(throws: PDFEngineError.internalFailure) {
            try QPDFPagesBridge.split(input(try PDFFixtures.plain(in: dir.url)), into: parts(pages, in: folder))
        }
        #expect(try names(in: folder).isEmpty)
    }

    // MARK: Optimise

    @Test func aPhotoIsNotMadeBiggerByKeepingItsStreams() throws {
        let dir = try TempDir()
        let source = try PDFFixtures.photo(in: dir.url)
        let output = dir.url.appending(path: "small.pdf")
        try QPDFPagesBridge.optimise(input(source), mode: .keepStreams, to: output)
        #expect(try bytes(output) <= bytes(source))
        try check(output)
    }

    @Test func textGetsSmallerAndStaysText() throws {
        let dir = try TempDir()
        let source = try PDFFixtures.plain(in: dir.url, pages: 30)
        let output = dir.url.appending(path: "small.pdf")
        try QPDFPagesBridge.optimise(input(source), mode: .recompress, to: output)
        #expect(try bytes(output) < bytes(source))
        #expect(PDFDocument(url: output)?.page(at: 29)?.string?.contains("page 30 of 30") == true)
    }

    /// The level is a process-wide setting of qpdf's: a call after an optimise must compress as one before it did.
    @Test func theCompressionLevelIsPutBack() throws {
        let dir = try TempDir()
        let source = try PDFFixtures.longText(in: dir.url)
        let sizes = try ["before", "best", "after"].map { name -> Int in
            let output = dir.url.appending(path: "\(name).pdf")
            if name == "best" {
                try QPDFPagesBridge.optimise(input(source), mode: .recompress, to: output)
            } else {
                try QPDFWriterBridge.write(source, password: nil, mode: .preserve, to: output)
            }
            return try bytes(output)
        }
        #expect(sizes[1] < sizes[0] && sizes[2] == sizes[0], "\(sizes)")
    }

    @Test(arguments: [QPDFPagesBridge.Optimise.keepStreams, .recompress])
    func optimiseKeepsTheEncryption(mode: QPDFPagesBridge.Optimise) throws {
        let dir = try TempDir()
        let output = dir.url.appending(path: "small.pdf")
        try QPDFPagesBridge.optimise(input(try locked(dir.url), user), mode: mode, to: output)
        let info = try PDFInspector.inspect(output, password: JobSecret(utf8: user))
        #expect(info.encryption == Self.aes128 && info.matched == .user && info.pageCount == 2)
        #expect(throws: PDFEngineError.outputExists) {
            try QPDFPagesBridge.optimise(input(try PDFFixtures.plain(in: dir.url)), mode: mode, to: output)
        }
    }

    // MARK: Write like

    @Test func aPDFKitWriteGetsTheOriginalsEncryptionBack() throws {
        let dir = try TempDir()
        let original = try locked(dir.url)
        let document = try #require(PDFDocument(url: original))
        #expect(document.unlock(withPassword: user))
        let copy = PDFDocument()
        for index in 0..<document.pageCount { copy.insert(try #require(document.page(at: index)), at: index) }
        let content = dir.url.appending(path: "content.pdf")
        #expect(copy.write(to: content))
        #expect(try PDFInspector.inspect(content, password: nil).encryption == .none)
        let output = dir.url.appending(path: "like.pdf")

        try QPDFPagesBridge.write(input(content), like: input(original, user), to: output)

        let info = try PDFInspector.inspect(output, password: JobSecret(utf8: user))
        #expect(info.encryption == Self.aes128 && info.matched == .user && info.pageCount == 2)
        #expect(
            info.permissions == (try PDFInspector.inspect(original, password: JobSecret(utf8: user)).permissions))
        #expect(try PDFInspector.inspect(output, password: JobSecret(utf8: owner)).matched.includesOwner)
        try check(output, password: user)
    }

    /// The content's own encryption goes, whether the original has any or not.
    @Test func aLockedContentTakesTheOriginalsEncryptionOrNone() throws {
        let dir = try TempDir()
        let (content, plain) = (input(try locked(dir.url), user), input(try PDFFixtures.plain(in: dir.url)))
        let original = input(try r6File(in: dir.url, user: owner), owner)
        let outputs = ["r6-like.pdf", "plain-like.pdf"].map { dir.url.appending(path: $0) }
        try QPDFPagesBridge.write(content, like: original, to: outputs[0])
        try QPDFPagesBridge.write(content, like: plain, to: outputs[1])
        #expect(try PDFInspector.inspect(outputs[0], password: JobSecret(utf8: owner)).matched == .both)
        try expectUnlocked(outputs[1], pages: 2)
    }

    @Test func aWrongPasswordForTheOriginalWritesNothing() throws {
        let dir = try TempDir()
        let output = dir.url.appending(path: "like.pdf")
        let (content, original) = (try PDFFixtures.plain(in: dir.url), try locked(dir.url))
        #expect(throws: PDFEngineError.wrongPassword) {
            try QPDFPagesBridge.write(input(content), like: input(original, "not " + user), to: output)
        }
        #expect(!FileManager.default.fileExists(atPath: output.path))
    }

    // MARK: The boundary

    @Test func aPasswordWithANulByteIsRefusedByEveryCall() throws {
        let dir = try TempDir()
        let plain = try PDFFixtures.plain(in: dir.url)
        let bad = QPDFPagesBridge.Input(url: plain, password: JobSecret(bytes: [97, 0, 98]))
        let output = dir.url.appending(path: "x.pdf")
        let calls: [() throws -> Void] = [
            { try QPDFPagesBridge.merge([input(plain), bad], to: output) },
            { try QPDFPagesBridge.split(bad, into: [.init(pages: [1], output: output)]) },
            { try QPDFPagesBridge.optimise(bad, mode: .recompress, to: output) },
            { try QPDFPagesBridge.write(input(plain), like: bad, to: output) },
            { try QPDFPagesBridge.write(bad, like: input(plain), to: output) },
        ]
        for call in calls { #expect(throws: PDFEngineError.unusablePassword) { try call() } }
        #expect(!FileManager.default.fileExists(atPath: output.path))
    }

    @Test func missingArgumentsAreAnInternalFault() {
        #expect(zv_pdf_merge(nil, 0, nil, nil) == ZV_PDF_INTERNAL)
        #expect(zv_pdf_split(nil, nil, nil, nil, 0, nil, nil, nil, nil) == ZV_PDF_INTERNAL)
        #expect(zv_pdf_optimise(nil, nil, ZV_PDF_OPTIMISE_RECOMPRESS, nil) == ZV_PDF_INTERNAL)
        #expect(zv_pdf_write_like(nil, nil, nil, nil) == ZV_PDF_INTERNAL)
    }

    /// A worker of another build may answer without the count.
    @Test func aPreflightWithoutAnOutlineCountReadsZero() throws {
        let preflight = PDFPreflight(pageCount: 3, outlineCount: 2)
        let encoded = try JSONEncoder().encode(preflight)
        #expect(try JSONDecoder().decode(PDFPreflight.self, from: encoded) == preflight)
        var fields = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        fields["outlineCount"] = nil
        let older = try JSONSerialization.data(withJSONObject: fields)
        #expect(try JSONDecoder().decode(PDFPreflight.self, from: older) == PDFPreflight(pageCount: 3))
    }
}
