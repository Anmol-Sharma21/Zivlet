import Foundation
import TestSupport
import Testing
import ZivletFinderMenu

@Suite struct NewItemMakerTests {
    private let dir: TempDir
    private let maker: NewItemMaker
    private let templates: URL

    init() throws {
        dir = try TempDir()
        templates = try dir.folder("templates")
        try Data("blank document".utf8).write(to: templates.appending(path: "Blank.docx"))
        maker = NewItemMaker(templates: templates)
    }

    @Test func aTextFileIsCreatedEmptyAndNamedUntitled() throws {
        let folder = try dir.folder("a")
        let url = try maker.makeFile(.text, in: folder)
        #expect(url.lastPathComponent == "Untitled.txt")
        #expect(try Data(contentsOf: url).isEmpty)
    }

    @Test func aTakenNameGetsTheNextNumberAndKeepsTheOldFile() throws {
        let folder = try dir.folder("b")
        let first = try maker.makeFile(.text, in: folder)
        try Data("mine".utf8).write(to: first)
        #expect(try maker.makeFile(.text, in: folder).lastPathComponent == "Untitled 2.txt")
        #expect(try maker.makeFile(.text, in: folder).lastPathComponent == "Untitled 3.txt")
        #expect(try String(contentsOf: first, encoding: .utf8) == "mine")
    }

    @Test func aDanglingLinkCountsAsTaken() throws {
        let folder = try dir.folder("link")
        let elsewhere = folder.appending(path: "elsewhere")
        try FileManager.default.createSymbolicLink(
            at: folder.appending(path: "Untitled.txt"), withDestinationURL: elsewhere)
        #expect(try maker.makeFile(.text, in: folder).lastPathComponent == "Untitled 2.txt")
        #expect(!FileManager.default.fileExists(atPath: elsewhere.path))
    }

    @Test func anOfficeFileIsACopyOfItsTemplate() throws {
        let url = try maker.makeFile(.word, in: try dir.folder("c"))
        #expect(url.lastPathComponent == "Untitled.docx")
        #expect(try Data(contentsOf: url) == Data("blank document".utf8))
    }

    @Test func aMissingTemplateIsReportedAndLeavesNothingBehind() throws {
        let folder = try dir.folder("d")
        #expect(throws: NewItemError.missingTemplate) { try maker.makeFile(.excel, in: folder) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    @Test func foldersAreNumberedToo() throws {
        let folder = try dir.folder("e")
        #expect(try maker.makeFolder(in: folder).lastPathComponent == "untitled folder")
        #expect(try maker.makeFolder(in: folder).lastPathComponent == "untitled folder 2")
    }

    /// Shell and AppleScript metacharacters in a folder name are only characters.
    @Test func aFolderNameWithQuotesAndCommandsIsJustAName() throws {
        let folder = try dir.folder(#"it's "$(touch pwned)" \ & `x`"#)
        let url = try maker.makeFile(.markdown, in: folder)
        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["Untitled.md"])
    }

    @Test(arguments: [
        ("notes.json", "notes 2.json"), ("Makefile", "Makefile 2"), (".env", ".env 2"), ("a.tar.gz", "a.tar 2.gz"),
        ("  spaced.txt ", "spaced 2.txt"),
    ]) func aTypedNameKeepsItsExtension(typed: String, second: String) throws {
        let folder = try dir.folder(UUID().uuidString)
        let first = try maker.makeFile(named: typed, in: folder)
        #expect(first.lastPathComponent == typed.trimmingCharacters(in: .whitespaces))
        #expect(try maker.makeFile(named: typed, in: folder).lastPathComponent == second)
    }

    @Test(arguments: [
        "", "  ", ".", "..", "a/b.txt", "../up.txt", "a:b", "line\nbreak", String(repeating: "x", count: 256),
    ])
    func anUnusableNameIsRefused(typed: String) throws {
        let folder = try dir.folder(UUID().uuidString)
        #expect(throws: NewItemError.invalidName) { try maker.makeFile(named: typed, in: folder) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    @Test func aTypedOfficeNameGetsTheTemplateSoItOpens() throws {
        let url = try maker.makeFile(named: "Report.DOCX", in: try dir.folder("f"))
        #expect(url.lastPathComponent == "Report.DOCX")
        #expect(try Data(contentsOf: url) == Data("blank document".utf8))
    }

    @Test func aFolderThatRefusesWritesIsReported() throws {
        let folder = try dir.folder("locked")
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        #expect(throws: NewItemError.notWritable) { try maker.makeFile(.text, in: folder) }
        #expect(throws: NewItemError.notWritable) { try maker.makeFolder(in: folder) }
    }

    @Test(arguments: [
        NewItemError.invalidName, .missingTemplate, .notWritable, .noFreeName, .failed,
    ]) func everyErrorHasItsOwnWords(error: NewItemError) {
        let others: [NewItemError] = [.invalidName, .missingTemplate, .notWritable, .noFreeName, .failed]
        #expect(others.filter { NewItemCopy.message($0) == NewItemCopy.message(error) } == [error])
    }

    /// The templates the extension ships: one for every kind that needs one, each a ZIP package.
    @Test(arguments: NewFileKind.allCases.filter { $0.templateName != nil })
    func everyTemplateShips(kind: NewFileKind) throws {
        let shipped = URL(filePath: #filePath).appending(path: "../../../../../Extensions/FinderMenu/Templates")
            .standardizedFileURL
        let name = try #require(kind.templateName)
        let data = try Data(contentsOf: shipped.appending(path: name))
        #expect(data.starts(with: [0x50, 0x4B, 0x03, 0x04]))
    }
}
