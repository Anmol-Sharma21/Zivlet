import Foundation
import OfficeTestSupport
import TestSupport
import Testing
import ZivletCore

@testable import EngineOfficeCrypto

/// What `zivlet-office-probe check` says of a file another program made.
@Suite("Office file report")
struct OfficeFileReportTests {
    private let dir: TempDir
    private let package = OOXMLFixtures.docx.package(.small)
    private let password = UUID().uuidString + "-पास"

    init() throws { dir = try TempDir() }

    private func report(_ url: URL, _ typed: String) -> OfficeFileReport {
        OfficeFileReport(of: url, password: JobSecret(utf8: typed))
    }

    private func secret() throws -> SecureBytes { try OfficeRun.utf16(JobSecret(utf8: password)) }

    @Test func aFileOfOurs() throws {
        let url = try TestContainer.locked(package, secret(), in: dir)
        let right = report(url, password)
        #expect(right.kind == "agile" && right.passwordOpens == true && right.contentIsSound == true)
        #expect(right.hmacKeyBytes == 64 && right.encryptionBlockSize == 0 && right.isSound)
        let wrong = report(url, "x" + password)
        #expect(wrong.passwordOpens == false && wrong.contentIsSound == nil && !wrong.isSound)
        #expect(wrong.hmacKeyBytes == 64)
    }

    @Test func aChangedFileOpensButIsNotSound() throws {
        let url = try TestContainer.locked(package, secret(), in: dir)
        var bytes = try Data(contentsOf: url)
        bytes[20_000] ^= 1
        try bytes.write(to: url)
        let report = report(url, password)
        #expect(report.passwordOpens == true && report.contentIsSound == false && !report.isSound)
    }

    /// The HMAC is right, the package inside is not: the tool must not blame the password or the HMAC.
    @Test func aSealedFileWithABadSizeIsNotBlamedOnTheHMAC() throws {
        let (stream, descriptor) = try Agile.resealed(package, secret()) {
            Data(repeating: 0xFF, count: 8) + $0.dropFirst(8)
        }
        let report = try report(TestContainer.agile(stream, descriptor, in: dir), password)
        #expect(report.passwordOpens == true && report.contentIsSound == true && !report.isSound)
        #expect(report.failure?.isEmpty == false)
    }

    /// The password check itself did not run, so nothing may be said of the password.
    @Test func aPasswordThatCannotBeTriedIsNotCalledWrong() throws {
        let url = try TestContainer.locked(package, secret(), in: dir)
        let report = report(url, "")
        #expect(report.passwordOpens == nil && report.contentIsSound == nil && !report.isSound)
        #expect(report.failure?.isEmpty == false)
    }

    @Test func aChangedOffice2007FileOpensButIsNotSound() throws {
        let url = try TestContainer.standard(package, secret(), in: dir) { $0[20_000] ^= 1 }
        let right = report(url, password)
        #expect(right.passwordOpens == true && right.contentIsSound == false && !right.isSound)
        let wrong = report(url, password + "x")
        #expect(wrong.passwordOpens == false && wrong.contentIsSound == nil)
    }

    @Test func anOffice2007FileHasNoHMAC() throws {
        let report = try report(TestContainer.standard(package, secret(), in: dir), password)
        #expect(report.kind == "standard" && report.isSound)
        #expect(report.hmacKeyBytes == nil && report.encryptionBlockSize == nil)
    }

    @Test func aFileWithoutAPasswordIsOnlyNamed() throws {
        let url = dir.url.appending(path: "Open.docx")
        try package.write(to: url)
        let report = report(url, password)
        #expect(report.kind == "plain" && report.passwordOpens == nil && !report.isSound)
    }

    /// Office names the cipher in the transform's stream, which ours leaves empty (2.1.9).
    @Test func theBlockSizeIsReadAfterTheCiphersName() {
        let own = DataSpaces.transform
        #expect(DataSpaces.encryptionBlockSize(in: own) == 0)
        let head = Array(own.dropLast(16))
        let named = head + [6, 0, 0, 0] + Array("AES256".utf8) + [0, 0] + [16, 0, 0, 0] + [0, 0, 0, 0, 4, 0, 0, 0]
        #expect(DataSpaces.encryptionBlockSize(in: named) == 16)
        #expect(DataSpaces.encryptionBlockSize(in: head) == nil)
        #expect(DataSpaces.encryptionBlockSize(in: head + [0xFF, 0xFF, 0xFF, 0xFF]) == nil)
    }

    // MARK: - The tool itself

    private func run(_ arguments: [String], typing text: String?) throws -> ProbeTool.Answer {
        try ProbeTool.run(arguments, typing: text.map { [$0] } ?? [])
    }

    @Test func theToolReadsThePasswordFromItsInput() throws {
        let url = try TestContainer.locked(package, secret(), in: dir)
        let right = try run(["check", url.path], typing: password)
        #expect(right.status == 0)
        #expect(
            right.output == """
                kind: agile
                password opens it: yes
                HMAC matches: yes
                HMAC key length: 64
                EncryptionBlockSize: 0

                """)
        let wrong = try run(["check", url.path], typing: password + "x")
        #expect(wrong.status == 1 && wrong.output.contains("password opens it: no\nHMAC matches: not checked"))
        var changed = try Data(contentsOf: url)
        changed[20_000] ^= 1
        try changed.write(to: url)
        let damaged = try run(["check", url.path], typing: password)
        #expect(damaged.status == 1 && damaged.output.contains("password opens it: yes\nHMAC matches: no\n"))
        #expect(!(right.output + right.errors + wrong.output + wrong.errors).contains(password))
    }

    @Test func theToolTakesNoPasswordAsAnArgument() throws {
        let refused = try run(["check", "/some/file.docx", password], typing: nil)
        #expect(refused.status == 2 && refused.output.isEmpty && !refused.errors.contains(password))
        #expect(refused.errors.contains("standard input"))
    }
}
