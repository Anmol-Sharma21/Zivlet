import EngineTestSupport
import Foundation
import PDFKit
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import EnginePDF

/// Merge keeps every field on every page. qpdf gives each page of a later file fields of its own, so a name
/// that shows on several pages becomes several fields, and only fields counted page by page add up.
@Suite("A merge keeps the fields of every page")
struct MergeFormsTests {
    private func merge(_ rest: URL...) throws -> PDFToolSpec { .merge(others: try rest.map(PDFToolRig.item)) }

    private func widgets(_ url: URL) throws -> [PDFAnnotation] {
        let document = try #require(PDFDocument(url: url))
        return (0..<document.pageCount).compactMap { document.page(at: $0) }.flatMap(\.annotations)
            .filter { $0.type == "Widget" }
    }

    @Test(arguments: [true, false])
    func fieldsAreCountedPageByPage(formFirst: Bool) async throws {
        let rig = try PDFToolRig()
        let spanning = try PDFFixtures.fieldOnTwoPages(in: rig.dir.url)
        let form = try PDFFixtures.acroForm(in: rig.dir.url)
        let (one, two) = (
            try PDFInspector.inspect(spanning, password: nil), try PDFInspector.inspect(form, password: nil)
        )
        #expect(one.fieldsOnPages == 2 && one.signaturesOnPages == 0)
        #expect(two.fieldsOnPages == two.fieldCount && two.signaturesOnPages == 1)

        let output = try await rig.run(try merge(formFirst ? form : spanning), formFirst ? spanning : form).output

        let merged = try PDFInspector.inspect(output.url, password: nil)
        #expect(merged.fieldsOnPages == one.fieldsOnPages + two.fieldsOnPages && merged.signaturesOnPages == 1)
    }

    /// A later file's form is taken over once, not once for every page it shows on.
    @Test func aLargeFormIsCopiedOnce() async throws {
        let rig = try PDFToolRig()
        let first = try PDFFixtures.plain(in: rig.dir.url, name: "plain.pdf", pages: 1)
        let form = try PDFFixtures.formTree(in: rig.dir.url, pages: 80, fields: 20)

        let output = try await rig.run(try merge(form), first).output

        #expect(output.byteCount < 2 * PDFEngine.size(of: form))
        let (before, after) = (
            try PDFInspector.inspect(form, password: nil), try PDFInspector.inspect(output.url, password: nil)
        )
        #expect(after.fieldCount == before.fieldCount && after.fieldsOnPages == before.fieldsOnPages)
    }

    /// The field that shows on every page is still one field, and no name changes unless the first file has it.
    @Test(arguments: [true, false])
    func namesAndValuesStayUnlessTheFirstFileHasThem(firstHasThem: Bool) async throws {
        let rig = try PDFToolRig()
        let form = try PDFFixtures.formTree(in: rig.dir.url, pages: 3, fields: 2)
        let first =
            firstHasThem ? form : try PDFFixtures.plain(in: rig.dir.url, name: "plain.pdf", pages: 1)

        let output = try await rig.run(try merge(form), first).output

        let (before, all) = (try widgets(form), try widgets(output.url))
        let copied = all.suffix(before.count)
        #expect(copied.map(\.widgetStringValue) == before.map(\.widgetStringValue))
        let renamed = { (name: String?) in name?.replacingOccurrences(of: "+1", with: "") }
        #expect(copied.map(\.fieldName).map(renamed) == before.map(\.fieldName))
        #expect((copied.map(\.fieldName) == before.map(\.fieldName)) == !firstHasThem)
        let count = try PDFInspector.inspect(form, password: nil).fieldCount
        #expect(try PDFInspector.inspect(output.url, password: nil).fieldCount == count * (firstHasThem ? 2 : 1))
    }

    /// One file's surplus must not stand in for what another one lost.
    @Test func aLostFieldIsNoticedBesideOneThatWasCopiedTwice() async throws {
        let rig = try PDFToolRig()
        let plain = try PDFFixtures.plain(in: rig.dir.url, name: "plain.pdf", pages: 1)
        let spanning = try PDFFixtures.fieldOnTwoPages(in: rig.dir.url)
        let form = try PDFFixtures.namedField(in: rig.dir.url, name: "form.pdf")
        try await expectForms(rig, planned: [plain, spanning, form], merged: [plain, spanning, plain])
    }

    @Test func aLostSignatureFieldIsNoticed() async throws {
        let rig = try PDFToolRig()
        let form = try PDFFixtures.acroForm(in: rig.dir.url)
        let count = try PDFInspector.inspect(form, password: nil).fieldCount
        let other = try PDFFixtures.textFields(in: rig.dir.url, name: "texts.pdf", count: count)
        try await expectForms(rig, planned: [form, form], merged: [form, other])
    }

    private func expectForms(_ rig: PDFToolRig, planned: [URL], merged: [URL]) async throws {
        let plan = try await rig.prepare(.merge(others: planned.dropFirst().map(PDFToolRig.item)), planned[0])
        let staged = rig.workspace.stagedFile
        try FileManager.default.removeItem(at: staged)
        try QPDFPagesBridge.merge(merged.map { .init(url: $0, password: nil) }, to: staged)
        let output = StagedOutput(format: .pdf, url: staged, byteCount: PDFEngine.size(of: staged))
        await #expect(throws: JobError.verificationFailed(PDFVerifyFailure.forms.message)) {
            try await rig.engine.verify(output, plan: plan, secrets: nil)
        }
    }

    /// PDFKit writes widgets without a form in the catalog.
    @Test(arguments: [true, false])
    func aWidgetOnlyFormMergesWithARealOne(widgetsFirst: Bool) async throws {
        let rig = try PDFToolRig()
        let (loose, form) = (try PDFFixtures.form(in: rig.dir.url), try PDFFixtures.acroForm(in: rig.dir.url))
        let files = widgetsFirst ? [loose, form] : [form, loose]
        let expected = try files.flatMap { try widgets($0) }

        let output = try await rig.run(try merge(files[1]), files[0]).output

        let kept = try widgets(output.url)
        #expect(!expected.isEmpty && kept.count == expected.count)
        #expect(kept.map(\.widgetFieldType) == expected.map(\.widgetFieldType))
        #expect(kept.map(\.bounds) == expected.map(\.bounds))
        // A name that both files use is told apart in the second one.
        for (after, before) in zip(kept, expected) {
            #expect(after.fieldName?.hasPrefix(before.fieldName ?? "?") == true)
        }
    }
}
