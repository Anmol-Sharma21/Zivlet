import EngineTestSupport
import Foundation
import PDFKit
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import EnginePDF

/// Compress: smaller or left alone, with the input's encryption as it was.
@Suite("Compress makes a PDF smaller or leaves it alone")
struct CompressTests {
    private let user = randomPassword("user")
    private let owner = randomPassword("owner")

    private func secret(_ text: String) -> JobSecret { JobSecret(utf8: text) }

    /// Nothing is left beside the staged file, whatever was tried on the way.
    private func expectOnlyTheStagedFile(_ rig: PDFToolRig) throws {
        let folder = rig.workspace.stagedFile.deletingLastPathComponent()
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["staged.pdf"])
    }

    private func compress(
        _ source: URL, _ level: CompressLevel, _ secrets: JobSecrets? = nil, in dir: TempDir
    ) async throws -> (bytes: Int64, url: URL, notes: [PlanNote]) {
        let rig = try PDFToolRig()
        let (output, plan) = try await rig.run(.compress(level), source, secrets)
        try expectOnlyTheStagedFile(rig)
        let kept = dir.url.appending(path: "\(UUID().uuidString).pdf")
        try FileManager.default.copyItem(at: output.url, to: kept)
        #expect(output.url == rig.workspace.stagedFile && output.byteCount == PDFEngine.size(of: kept))
        return (output.byteCount, kept, plan.notes)
    }

    @Test func eachPresetIsSmallerThanTheOneBefore() async throws {
        let dir = try TempDir()
        let source = try PDFFixtures.photos(in: dir.url)
        var last = PDFEngine.size(of: source)
        for level in [CompressLevel.light, .balanced, .strong] {
            let result = try await compress(source, level, in: dir)
            #expect(result.bytes < last, "\(level)")
            #expect(result.notes.isEmpty)
            let document = try #require(PDFDocument(url: result.url))
            #expect(document.pageCount == 2)
            #expect(document.page(at: 1)?.string?.contains("Zivlet test page 2") == true)
            last = result.bytes
        }
    }

    @Test func losslessNeverMakesAFileBigger() async throws {
        let dir = try TempDir()
        let text = try PDFFixtures.plain(in: dir.url, pages: 63)
        let smaller = try await compress(text, .lossless, in: dir)
        #expect(smaller.bytes < PDFEngine.size(of: text))
        #expect(PDFDocument(url: smaller.url)?.page(at: 62)?.string?.contains("page 63 of 63") == true)

        let rig = try PDFToolRig()
        #expect(try await rig.refusal(.compress(.lossless), smaller.url) == .alreadyOptimal)
        #expect(try rig.leftovers().isEmpty)
    }

    @Test func aPresetThatGainsNothingLeavesTheFileAsItIs() async throws {
        let rig = try PDFToolRig()
        let source = try PDFFixtures.outlined(in: rig.dir.url)
        #expect(try await rig.refusal(.compress(.balanced), source) == .alreadyOptimal)
        #expect(try rig.leftovers().isEmpty)
    }

    @Test func losslessKeepsAFormAndBookmarks() async throws {
        let dir = try TempDir()
        let form = try PDFFixtures.acroForm(in: dir.url)
        let before = try PDFInspector.inspect(form, password: nil)
        let result = try await compress(form, .lossless, in: dir)
        let after = try PDFInspector.inspect(result.url, password: nil)
        #expect(result.notes == [.signaturesBroken] && after.fieldCount == before.fieldCount && before.fieldCount > 0)
    }

    @Test(arguments: [CompressLevel.light, .balanced, .strong, .fitUnder(bytes: 1_000)])
    func aLossyLevelWarnsAboutAForm(level: CompressLevel) async throws {
        let rig = try PDFToolRig()
        let form = try PDFFixtures.form(in: rig.dir.url)
        #expect(try await rig.prepare(.compress(level), form).notes == [.lossyOnForms, .signaturesBroken])
        #expect(try await rig.prepare(.compress(.lossless), form).notes == [.signaturesBroken])
        #expect(try await rig.prepare(.compress(level), try PDFFixtures.plain(in: rig.dir.url)).notes.isEmpty)
    }

    @Test(arguments: [CompressLevel.lossless, .balanced], [40, 128])
    func anOldCipherAndItsPasswordsStay(level: CompressLevel, keyLength: Int) async throws {
        let dir = try TempDir()
        let source = try PDFFixtures.photos(in: dir.url, user: user, owner: owner, keyLength: keyLength)
        let before = try PDFInspector.inspect(source, password: secret(user))
        let result = try await compress(source, level, JobSecrets(input: secret(user)), in: dir)
        let after = try PDFInspector.inspect(result.url, password: secret(user))
        #expect(after.encryption == before.encryption && after.permissions == before.permissions)
        #expect(after.matched == .user && !after.opensWithoutPassword)
        #expect(try PDFInspector.inspect(result.url, password: secret(owner)).matched.includesOwner)
    }

    /// Compress needs no permission, so the user password is enough and the restrictions stay.
    @Test(arguments: [true, false])
    func aRestrictedR6FileStaysOne(asOwner: Bool) async throws {
        let dir = try TempDir()
        let source = try restrictedPhotos(in: dir, user: user)
        let before = try PDFInspector.inspect(source, password: secret(user))
        let typed = secret(asOwner ? owner : user)
        let result = try await compress(source, .balanced, JobSecrets(input: typed), in: dir)
        let after = try PDFInspector.inspect(result.url, password: secret(user))
        #expect(after.encryption == before.encryption && after.permissions == before.permissions)
        #expect(after.matched == .user && before.permissions != .all)
    }

    /// PDFKit cannot use such a password; qpdf opens the file, so the tool works all the same.
    @Test func aPasswordPDFKitCannotUseWorks() async throws {
        let dir = try TempDir()
        let source = try restrictedPhotos(in: dir, user: "caf\u{E9}-\(user)")
        let result = try await compress(
            source, .strong, JobSecrets(input: secret("cafe\u{301}-\(user)")), in: dir)
        #expect(try PDFInspector.inspect(result.url, password: secret("caf\u{E9}-\(user)")).matched == .user)
    }

    private func restrictedPhotos(in dir: TempDir, user: String) throws -> URL {
        let parameters = R6Parameters(
            user: secret(user), owner: secret(owner), permissions: R6Permissions(extract: false, modifyOther: false))
        let source = dir.url.appending(path: "r6-photos.pdf")
        try QPDFWriterBridge.write(
            try PDFFixtures.photos(in: dir.url), password: nil, mode: .encryptR6(parameters), to: source)
        return source
    }

    @Test func aLockedFileNeedsItsPassword() async throws {
        let rig = try PDFToolRig()
        let source = try PDFFixtures.encrypted(in: rig.dir.url, keyLength: 128, user: user, owner: owner)
        #expect(try await rig.refusal(.compress(.light), source) == .passwordRequired)
        let wrong = JobSecrets(input: secret("not " + user))
        #expect(try await rig.refusal(.compress(.light), source, wrong) == .wrongPassword)
        #expect(try rig.leftovers().isEmpty)
    }

    @Test func aFullDiskIsSaidBeforeAnythingIsWritten() async throws {
        let rig = try PDFToolRig()
        let source = try PDFFixtures.plain(in: rig.dir.url)
        let context = ExecutionContext(outputByteLimit: PDFEngine.size(of: source))
        #expect(try await rig.refusal(.compress(.lossless), source, context: context) == .diskFull)
        #expect(try rig.leftovers().isEmpty)
    }

    /// A page drawn as a picture keeps the page count and loses the words.
    @Test func verifyMissesTheTextOfPageOne() async throws {
        let rig = try PDFToolRig()
        let source = try PDFFixtures.photos(in: rig.dir.url)
        let (output, plan) = try await rig.run(.compress(.strong), source)
        try FileManager.default.removeItem(at: output.url)
        try QPDFPagesBridge.merge(
            try (1...2).map { .init(url: try PDFFixtures.photo(in: rig.dir.url, name: "\($0).pdf"), password: nil) },
            to: output.url)
        await #expect(throws: JobError.verificationFailed(PDFVerifyFailure.text.message)) {
            try await rig.engine.verify(output, plan: plan, secrets: nil)
        }
    }

    /// Why a locked input is redrawn under a one-off password: what lies on the disk meanwhile is locked as well.
    @Test func whatPDFKitWritesOfALockedFileIsLocked() throws {
        let dir = try TempDir()
        let oneOff = randomPassword()
        let (locked, redrawn) = (try r6File(in: dir.url, user: oneOff), dir.url.appending(path: "redrawn.pdf"))
        try QuartzCompressor.write(locked, password: secret(oneOff), .balanced, to: redrawn)
        let facts = try PDFInspector.inspect(redrawn, password: nil)
        #expect(facts.encryption != .none && !facts.opensWithoutPassword)
        #expect(try PDFInspector.inspect(redrawn, password: secret(oneOff)).pageCount == 2)
    }

    @Test func aCompressorNeverWritesOverAFile() throws {
        let dir = try TempDir()
        let source = try PDFFixtures.plain(in: dir.url)
        let mine = try dir.file("mine.pdf", "mine")
        #expect(throws: PDFEngineError.outputExists) {
            try QuartzCompressor.write(source, password: nil, .balanced, to: mine)
        }
        #expect(try String(contentsOf: mine, encoding: .utf8) == "mine")
    }
}
