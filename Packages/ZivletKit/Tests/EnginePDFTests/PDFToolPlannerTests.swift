import Foundation
import Testing
import ZivletCore
import ZivletEngineKit

@testable import EnginePDF

/// The pure half of the PDF tools: an input's facts in, a plan out.
@Suite("PDF tool plans follow from the inputs' facts")
struct PDFToolPlannerTests {
    private let staged = URL(filePath: "/tmp/.zivlet-x/staged.pdf")
    private let files = [URL(filePath: "/tmp/a.pdf"), URL(filePath: "/tmp/b.pdf")]
    private static let locked = PDFEncryption.standard(
        revision: 6, version: 5, streams: .aes256, strings: .aes256, files: .aes256)

    private func merge(_ facts: [PDFPreflight]) throws -> ExecutionPlan {
        try PDFToolPlanner.merge(files, facts: facts, stagedFile: staged)
    }

    @Test func aMergeAddsUpPagesAndFieldsAndKeepsTheFirstOutline() throws {
        let plan = try merge([
            PDFPreflight(pageCount: 3, hasAcroForm: true, outlineCount: 2, fieldsOnPages: 1),
            PDFPreflight(pageCount: 4, hasAcroForm: true, outlineCount: 9, fieldsOnPages: 2, signaturesOnPages: 1),
        ])
        #expect(plan.engine == .pdf && plan.lanes == [.cpu] && plan.stagedFile == staged && plan.notes.isEmpty)
        #expect(
            plan.stages == [
                .pdfMerge(
                    PDFMergeStage(
                        sources: files, pageCount: 7, fieldsOnPages: 3, signaturesOnPages: 1, hasForm: true,
                        outlineCount: 2, anyEncrypted: false))
            ])
        #expect(try JSONDecoder().decode(ExecutionPlan.self, from: JSONEncoder().encode(plan)) == plan)
    }

    @Test func aMergesNotesAreSaidOnce() throws {
        let locked = PDFPreflight(pageCount: 1, encryption: Self.locked, isTagged: true)
        #expect(try merge([locked, locked]).notes == [.passwordRemoved, .tagsNotKept])
        #expect(try merge([locked, PDFPreflight(pageCount: 1)]).notes == [.passwordRemoved])
    }
}
