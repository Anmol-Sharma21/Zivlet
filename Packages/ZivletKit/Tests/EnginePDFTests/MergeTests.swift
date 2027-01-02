import EngineTestSupport
import Foundation
import PDFKit
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import EnginePDF

/// Merge: every page of every input in order, in one file that is never locked.
@Suite("Merge writes one unlocked PDF")
struct MergeTests {
    private static let noCopying = R6Permissions(extract: false)
    private static let noAssembly = R6Permissions(assemble: false)
    private let user = randomPassword("user")
    private let owner = randomPassword("owner")

    private func merge(_ rest: URL...) throws -> PDFToolSpec { .merge(others: try rest.map(PDFToolRig.item)) }

    private func secret(_ text: String) -> JobSecret { JobSecret(utf8: text) }

    private func expectUnlocked(_ output: StagedOutput, pages: Int) throws {
        let facts = try PDFInspector.inspect(output.url, password: nil)
        #expect(facts.encryption == .none && facts.pageCount == pages && facts.permissions == .all)
        let document = try #require(PDFDocument(url: output.url))
        #expect(!document.isEncrypted && !document.isLocked && document.pageCount == pages)
        #expect(document.page(at: 0)?.string?.contains("Zivlet test page") == true)
    }

    /// The passwords open the inputs and go nowhere else.
    private func expectNoPassword(_ output: StagedOutput, _ plan: ExecutionPlan, _ passwords: [String]) throws {
        let (written, encoded) = (try Data(contentsOf: output.url), try JSONEncoder().encode(plan))
        #expect(written.range(of: Data("/Encrypt".utf8)) == nil)
        for password in passwords { #expect(!holds(written, password) && !holds(encoded, password)) }
    }

    @Test func threePlainFilesBecomeOne() async throws {
        let rig = try PDFToolRig()
        let files = try (1...3).map { try PDFFixtures.plain(in: rig.dir.url, name: "\($0).pdf", pages: $0 + 1) }

        let (output, plan) = try await rig.run(try merge(files[1], files[2]), files[0])

        #expect(plan.notes.isEmpty && output.url == rig.workspace.stagedFile && output.itemCount == nil)
        #expect(output.byteCount == PDFEngine.size(of: output.url))
        try expectUnlocked(output, pages: 9)
        let document = try #require(PDFDocument(url: output.url))
        #expect(document.page(at: 8)?.string?.contains("page 4 of 4") == true)
    }

    @Test func fieldsOfEveryFormStay() async throws {
        let rig = try PDFToolRig()
        let first = try PDFFixtures.namedField(in: rig.dir.url, name: "a.pdf", value: "first")
        let second = try PDFFixtures.namedField(in: rig.dir.url, name: "b.pdf", value: "second")
        let output = try await rig.run(try merge(second), first).output
        let document = try #require(PDFDocument(url: output.url))
        let widgets = (0..<2).compactMap { document.page(at: $0) }.flatMap(\.annotations)
        #expect(widgets.map(\.fieldName) == ["name", "name+1"])
    }

    /// Common in real forms: a name typed once shows on every page.
    @Test(arguments: [true, false])
    func aFieldShownOnTwoPagesDoesNotStopAMerge(formFirst: Bool) async throws {
        let rig = try PDFToolRig()
        let form = try PDFFixtures.fieldOnTwoPages(in: rig.dir.url)
        let plain = try PDFFixtures.plain(in: rig.dir.url)
        let output = try await rig.run(try merge(formFirst ? plain : form), formFirst ? form : plain).output
        let document = try #require(PDFDocument(url: output.url))
        let widgets = (0..<4).compactMap { document.page(at: $0) }.flatMap(\.annotations)
        #expect(widgets.map(\.widgetStringValue) == ["Zivlet", "Zivlet"])
    }

    @Test func theFirstFilesBookmarksAreKept() async throws {
        let rig = try PDFToolRig()
        let (outlined, plain) = (try PDFFixtures.outlined(in: rig.dir.url), try PDFFixtures.plain(in: rig.dir.url))
        let output = try await rig.run(try merge(plain), outlined).output
        #expect(try PDFInspector.inspect(output.url, password: nil).outlineCount == 3)
    }

    /// A link still goes to the page it went to.
    @Test func laterFilesKeepTheirPageLabelsAndTheLinksBetweenTheirPages() async throws {
        let rig = try PDFToolRig()
        let first = try PDFFixtures.plain(in: rig.dir.url, name: "plain.pdf", pages: 2)
        let labelled = try PDFFixtures.labelled(in: rig.dir.url)

        let output = try await rig.run(.merge(others: [PDFToolRig.item(labelled)]), first).output

        let merged = try #require(PDFDocument(url: output.url))
        #expect((2..<4).map { merged.page(at: $0)?.label } == ["A-1", "A-2"])
        let link = try #require(merged.page(at: 2)?.annotations.first?.destination?.page)
        #expect(merged.index(for: link) == 3)
    }

    /// The input fits and the output would not: what is written is counted as it is written.
    @Test func aMergeThatGrowsPastTheFreeSpaceStopsAndLeavesNothing() async throws {
        let rig = try PDFToolRig()
        let first = try PDFFixtures.plain(in: rig.dir.url, name: "plain.pdf", pages: 1)
        // Its objects are packed together, which a merge undoes.
        let packed = rig.dir.url.appending(path: "packed.pdf")
        try QPDFPagesBridge.optimise(
            .init(url: try PDFFixtures.formTree(in: rig.dir.url, pages: 9, fields: 9), password: nil),
            mode: .recompress, to: packed)
        let sources = try [PDFToolRig.item(packed)]
        let full = try await rig.run(.merge(others: sources), first).output.byteCount
        let second = try PDFToolRig()
        let limit = PDFEngine.size(of: first) + PDFEngine.size(of: packed) + 1
        #expect(full > limit)

        let error = try await second.refusal(
            .merge(others: sources), first, context: ExecutionContext(outputByteLimit: limit))

        #expect(error == .diskFull)
        #expect(try second.leftovers().isEmpty)
    }

    @Test func aLockedFileMergesIntoAnUnlockedOne() async throws {
        let rig = try PDFToolRig()
        let locked = try PDFFixtures.encrypted(in: rig.dir.url, keyLength: 128, user: user, owner: owner)
        let plain = try PDFFixtures.plain(in: rig.dir.url)
        let secrets = JobSecrets(others: [0: secret(user)])

        let (output, plan) = try await rig.run(try merge(locked), plain, secrets)

        #expect(plan.notes == [.passwordRemoved])
        try expectUnlocked(output, pages: 4)
        try expectNoPassword(output, plan, [user, owner])
    }

    @Test func aMergeOfLockedFilesOnlyIsUnlockedToo() async throws {
        let rig = try PDFToolRig()
        let first = try PDFFixtures.encrypted(in: rig.dir.url, keyLength: 128, user: user, owner: owner)
        let (r6User, r6Owner) = (randomPassword("user"), randomPassword("owner"))
        let second = try r6File(in: rig.dir.url, user: r6User, owner: r6Owner, permissions: Self.noCopying)
        let secrets = JobSecrets(input: secret(user), others: [0: secret(r6Owner)])

        let (output, plan) = try await rig.run(try merge(second), first, secrets)

        #expect(plan.notes == [.passwordRemoved])
        try expectUnlocked(output, pages: 4)
        try expectNoPassword(output, plan, [user, owner, r6User, r6Owner])
    }

    /// A password typed in one Unicode form and set in the other opens the file in every step.
    @Test func aPasswordInAnotherUnicodeFormOpensItsFile() async throws {
        let rig = try PDFToolRig()
        let (composed, decomposed) = ("caf\u{E9}-\(user)", "cafe\u{301}-\(user)")
        let first = try r6File(in: rig.dir.url, name: "a.pdf", user: composed)
        let second = try r6File(in: rig.dir.url, name: "b.pdf", user: decomposed)
        let secrets = JobSecrets(input: secret(decomposed), others: [0: secret(composed)])
        try expectUnlocked(try await rig.run(try merge(second), first, secrets).output, pages: 4)
    }

    @Test func aWrongPasswordNamesItsFile() async throws {
        let rig = try PDFToolRig()
        let locked = try PDFFixtures.encrypted(in: rig.dir.url, keyLength: 128, user: user, owner: owner)
        let plain = try PDFFixtures.plain(in: rig.dir.url)
        for others in [[1: secret("not " + user)], [:]] {
            let error = try await rig.refusal(try merge(plain, locked), plain, JobSecrets(others: others))
            #expect(error == .wrongPasswordForInput(2))
        }
        #expect(try await rig.refusal(try merge(plain), locked, nil) == .wrongPasswordForInput(0))
        #expect(try rig.leftovers().isEmpty)
    }

    /// The output keeps no restriction, so a file that has some needs its owner password.
    @Test(arguments: [noCopying, noAssembly])
    func aRestrictedFileNeedsItsOwnerPassword(permissions: R6Permissions) async throws {
        let rig = try PDFToolRig()
        let locked = try r6File(in: rig.dir.url, user: user, owner: owner, permissions: permissions)
        let plain = try PDFFixtures.plain(in: rig.dir.url)

        let refused = try await rig.refusal(try merge(locked), plain, JobSecrets(others: [0: secret(user)]))
        #expect(refused == .permissionNeeded(.allPermissions, input: 1))
        #expect(try rig.leftovers().isEmpty)

        let output = try await rig.run(try merge(locked), plain, JobSecrets(others: [0: secret(owner)])).output
        try expectUnlocked(output, pages: 4)
    }

    @Test func aFileWithRestrictionsAndNoPasswordNeedsItsOwnerPasswordToo() async throws {
        let rig = try PDFToolRig()
        let restricted = try PDFFixtures.restrictionsOnly(in: rig.dir.url, owner: owner, keyLength: 128)
        let plain = try PDFFixtures.plain(in: rig.dir.url)
        #expect(try await rig.refusal(try merge(plain), restricted) == .permissionNeeded(.allPermissions, input: 0))
        try expectUnlocked(
            try await rig.run(try merge(plain), restricted, JobSecrets(input: secret(owner))).output, pages: 4)
    }

    @Test func theTagsOfALaterFileAreNotKeptAndTheCardSaysSo() async throws {
        let rig = try PDFToolRig()
        let tagged = try PDFFixtures.raw(
            in: rig.dir.url, name: "tagged.pdf",
            objects: PDFFixtures.objects(catalog: "/StructTreeRoot 5 0 R", extra: ["<< /Type /StructTreeRoot >>"]))
        let plain = try PDFFixtures.plain(in: rig.dir.url)
        #expect(try await rig.prepare(try merge(tagged), plain).notes == [.tagsNotKept])
        #expect(try await rig.prepare(try merge(plain), tagged).notes.isEmpty)
    }

    /// The count is known before qpdf loads every file for the merge.
    @Test func moreThanTheMostPagesAreRefusedBeforeTheMerge() async throws {
        let rig = try PDFToolRig(engine: PDFEngine(limits: QPDFLimits(maxPages: 5)))
        let plain = try PDFFixtures.plain(in: rig.dir.url, pages: 3)
        let damaged = try rig.dir.file("note.pdf", "These words are not a PDF.")
        var error: (any Error)?
        do { _ = try await rig.prepare(try merge(plain, damaged), plain) } catch let caught { error = caught }
        #expect(error as? JobError == .unsupportedInput(.tooManyPages))
        #expect(try rig.leftovers().isEmpty)
    }

    /// The worker's validator does not know which plan a password came with, so the engine looks.
    @Test(arguments: [1, 98, -1])
    func aPasswordForAFileThatIsNotInTheMergeIsRefused(index: Int) async throws {
        let rig = try PDFToolRig()
        let plain = try PDFFixtures.plain(in: rig.dir.url)
        let plan = try await rig.prepare(try merge(plain), plain)
        let stray = JobSecrets(others: [index: secret(user)])
        let refused = JobError.internalInvariant(PDFEngine.strayPasswordMessage)
        await #expect(throws: refused) {
            try await rig.engine.execute(plan, context: ExecutionContext(), secrets: stray)
        }
        #expect(try rig.leftovers().isEmpty)
        let output = try await rig.engine.execute(plan, context: ExecutionContext(), secrets: nil)
        await #expect(throws: refused) { try await rig.engine.verify(output, plan: plan, secrets: stray) }
        await #expect(throws: refused) { _ = try await rig.prepare(try merge(plain), plain, stray) }
    }

    @Test func aPasswordForAnotherFileIsRefusedByAPlanWithOne() async throws {
        let rig = try PDFEngineTests.Rig()
        let plan = try rig.plan(try PDFFixtures.plain(in: rig.dir.url))
        await #expect(throws: JobError.internalInvariant(PDFEngine.strayPasswordMessage)) {
            try await PDFEngine().execute(
                plan, context: ExecutionContext(), secrets: JobSecrets(others: [0: secret(user)]))
        }
    }

    @Test func aMergeThatWouldNotFitIsRefusedBeforeQpdfRuns() async throws {
        let rig = try PDFToolRig()
        let plain = try PDFFixtures.plain(in: rig.dir.url)
        let limit = PDFEngine.size(of: plain) * 2
        let context = ExecutionContext(outputByteLimit: limit)
        #expect(try await rig.refusal(try merge(plain), plain, context: context) == .diskFull)
        #expect(try rig.leftovers().isEmpty)
    }

    @Test func verifyHoldsAMergeToItsPlan() async throws {
        let rig = try PDFToolRig()
        let form = try PDFFixtures.namedField(in: rig.dir.url, name: "form.pdf")
        let (output, plan) = try await rig.run(try merge(form), form)
        let stage = try #require(plan.stages.first?.pdfMerge)
        let cases: [(PDFMergeStage, PDFVerifyFailure)] = [
            (stage.with(pageCount: 3), .pageCount), (stage.with(fieldsOnPages: 1), .forms),
            (stage.with(fieldsOnPages: 3), .forms), (stage.with(signaturesOnPages: 1), .forms),
            (stage.with(outlineCount: 1), .outline),
        ]
        for (wrong, failure) in cases {
            let other = try ExecutionPlan(
                engine: .pdf, stages: [.pdfMerge(wrong)], stageWeights: [1], lanes: [.cpu], outputFormat: .pdf,
                stagedFile: plan.stagedFile)
            await #expect(throws: JobError.verificationFailed(failure.message)) {
                try await rig.engine.verify(output, plan: other, secrets: nil)
            }
        }
    }
}

extension PDFMergeStage {
    fileprivate func with(
        pageCount: Int? = nil, fieldsOnPages: Int? = nil, signaturesOnPages: Int? = nil, outlineCount: Int? = nil
    ) -> PDFMergeStage {
        PDFMergeStage(
            sources: sources, pageCount: pageCount ?? self.pageCount,
            fieldsOnPages: fieldsOnPages ?? self.fieldsOnPages,
            signaturesOnPages: signaturesOnPages ?? self.signaturesOnPages, hasForm: hasForm,
            outlineCount: outlineCount ?? self.outlineCount, anyEncrypted: anyEncrypted)
    }
}
