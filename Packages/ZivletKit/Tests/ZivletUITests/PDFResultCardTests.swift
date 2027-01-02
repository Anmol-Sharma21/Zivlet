import Foundation
import Testing
import ZivletCore
import ZivletEngineKit
import ZivletRuntime

@testable import ZivletUI

/// What the PDF tools and the folder outputs say on the card and the island.
@Suite("PDF tool results on the card and the island")
@MainActor
struct PDFResultCardTests {
    private enum Output {
        case file(String, Int64)
        case folder(String, files: Int, Int64)
        case failed(JobError)

        var state: JobState {
            switch self {
            case .file(let name, let bytes): .succeeded(Self.published(name, bytes, count: nil))
            case .folder(let name, let count, let bytes): .succeeded(Self.published(name, bytes, count: count))
            case .failed(let error): .failed(error)
            }
        }

        private static func published(_ name: String, _ bytes: Int64, count: Int?) -> PublishedOutput {
            PublishedOutput(
                url: URL(filePath: "/tmp/\(name)"), format: .pdf, byteCount: bytes, fileID: 1, modified: .distantPast,
                itemCount: count)
        }
    }

    private static func batch(
        _ outputs: [Output], tool: PDFToolSpec?, target: FormatID = .pdf, before: Int64 = 1_000_000,
        notes: [PlanNote] = []
    ) throws -> BatchSnapshot {
        let requests = try outputs.indices.map {
            try HUDFx.request("File \($0 + 1).pdf", bytes: before, format: .pdf, to: .png)
        }
        let id = BatchID()
        var snapshot = BatchSnapshot(
            batch: id, target: target, plan: RequestPlan(requests: requests, rejections: []), tool: tool)
        for (request, output) in zip(requests, outputs) {
            snapshot = snapshot.applying(.changed(id, request.id, output.state))
            snapshot = snapshot.applying(.noted(id, request.id, notes))
        }
        return snapshot.applying(.finished(id))
    }

    // MARK: Folders

    @Test func aFolderIsNamedWithItsFilesAndTheirSize() throws {
        let snapshot = try Self.batch([.folder("Report Pages", files: 16, 1_200_000)], tool: .split(.every(4)))
        let card = ResultCardModel(snapshot)
        #expect(card.title == "Saved Report Pages")
        #expect(card.sizeLine == "16 files · 1.2 MB")
        #expect(card.subtitle == "16 files · 1.2 MB")
        #expect(NotchHUDCopy.saved(snapshot) == "Saved Report Pages · 16 files · 1.2 MB")
        let lines = NotchResultCard.lines(card)
        #expect(lines.primary == "Saved Report Pages" && lines.secondary == "16 files · 1.2 MB")
        let toast = NotchHUDCopy.savedLine(snapshot)
        #expect(LinePart.joined(toast.primary) == "Saved Report Pages" && toast.secondary == "16 files · 1.2 MB")
        #expect(NotchHUDCopy.announcement(finished: snapshot).text == "Saved Report Pages")
    }

    @Test func severalFoldersAreCountedAsFolders() throws {
        let card = ResultCardModel(
            try Self.batch(
                [.folder("A Pages", files: 3, 400_000), .folder("B Pages", files: 1, 600_000)],
                tool: .split(.everyPage)))
        #expect(card.title == "Saved 2 folders" && card.sizeLine == "4 files · 1 MB")
    }

    /// A PDF of one page makes a picture beside it, a longer one a folder.
    @Test func foldersAndFilesTogetherAreCountedAsFiles() throws {
        let snapshot = try Self.batch(
            [.folder("A", files: 3, 400_000), .file("b.png", 600_000)], tool: nil, target: .png)
        #expect(ResultCardModel(snapshot).title == "Saved 4 files")
        #expect(NotchHUDCopy.saved(snapshot) == "Saved 4 files · 1 MB")
    }

    // MARK: Compress

    @Test func compressKeepsTheSizesLine() throws {
        let snapshot = try Self.batch(
            [.file("Report Compressed.pdf", 1_300_000)], tool: .compress(.balanced), before: 60_700_000)
        #expect(ResultCardModel(snapshot).sizeLine == "Report Compressed.pdf · 60.7 MB → 1.3 MB")
        #expect(NotchHUDCopy.saved(snapshot) == "Saved Report Compressed.pdf · 60.7 MB → 1.3 MB")
    }

    @Test func anOptimalFileAmongOthersIsANoteAndNotAFailure() throws {
        let snapshot = try Self.batch(
            [.file("a.pdf", 1), .failed(.alreadyOptimal), .file("c.pdf", 1)], tool: .compress(.balanced))
        let card = ResultCardModel(snapshot)
        #expect(card.phase == .succeeded && card.title == "Saved 2 files")
        #expect(card.notes == ["File 2.pdf: Already optimal: left as it is."])
        #expect(card.buttons == [.undo, .reveal, .open, .copy] && card.lingers != nil)
        #expect(snapshot.failures.isEmpty)
        #expect(BatchPresentation.logLine(snapshot) == "2 saved, 0 failed, 0 cancelled, 1 already optimal")
        #expect(!NotchHUDCopy.announcement(finished: snapshot).highPriority)
    }

    @Test func aBatchWithNothingToSaveSaysSoCalmly() throws {
        let one = try Self.batch([.failed(.alreadyOptimal)], tool: .compress(.lossless))
        let card = ResultCardModel(one)
        #expect(card.phase == .unchanged)
        #expect(card.title == "Already optimal: left as it is." && card.subtitle == "File 1.pdf")
        #expect(card.buttons == [.close] && card.notes.isEmpty && card.lingers != nil)
        let item = NotchHUDItem(id: .batch(one.batch), kind: .batch(one))
        #expect(!item.isFailure && !item.isCancelled)
        #expect(NotchHUDCopy.saved(one) == "Already optimal · File 1.pdf")
        #expect(NotchHUDCopy.announcement(finished: one).text == "Already optimal: left as it is.")
        let two = ResultCardModel(
            try Self.batch([.failed(.alreadyOptimal), .failed(.alreadyOptimal)], tool: .compress(.light)))
        #expect(two.title == "Already optimal: left as they are." && two.subtitle == "2 files")
    }

    @Test func manyOptimalFilesAreCountedInOneNote() throws {
        let optimal = Array(repeating: Output.failed(.alreadyOptimal), count: 5)
        let card = ResultCardModel(try Self.batch([.file("a.pdf", 1)] + optimal, tool: .compress(.light)))
        #expect(card.notes == ["5 files already optimal: left as they are."])
    }

    @Test func anOptimalFileDoesNotCountAmongTheFailures() throws {
        let card = ResultCardModel(
            try Self.batch(
                [.file("a.pdf", 1), .failed(.alreadyOptimal), .failed(.unsupportedInput(.pdfDamaged))],
                tool: .compress(.light)))
        #expect(card.phase == .partial && card.title == "Saved 1 of 2 files")
        #expect(card.subtitle == "File 3.pdf: This PDF is damaged.")
    }

    // MARK: Merge

    /// The batch knows the first file's size only, so "before" would be wrong.
    @Test func aMergeShowsTheNewSizeAlone() throws {
        let snapshot = try Self.batch([.file("Report Merged.pdf", 2_500_000)], tool: .merge(others: []))
        #expect(ResultCardModel(snapshot).sizeLine == "Report Merged.pdf · 2.5 MB")
        #expect(NotchHUDCopy.saved(snapshot) == "Saved Report Merged.pdf · 2.5 MB")
    }

    // MARK: While it works, and when it fails

    @Test(arguments: [
        (PDFToolSpec.compress(.light), "Compressing", "Compressing File 1.pdf"),
        (.split(.everyPage), "Splitting", "Splitting File 1.pdf"), (.merge(others: []), "Merging", "Merging PDFs"),
    ])
    func aWorkingToolSaysWhatItDoes(_ tool: PDFToolSpec, _ title: String, _ island: String) throws {
        let request = try HUDFx.request("File 1.pdf", format: .pdf, to: .png)
        let snapshot = BatchSnapshot(
            batch: BatchID(), target: .pdf, plan: RequestPlan(requests: [request], rejections: []), tool: tool)
        #expect(HUDCopy.title(snapshot) == title)
        #expect(NotchHUDCopy.workingTitle(snapshot) == island)
    }

    @Test(arguments: [
        (PDFToolSpec.compress(.light), "None of the 2 files could be compressed"),
        (.split(.everyPage), "None of the 2 files could be split"),
    ])
    func aToolThatFailsForEveryFileSaysWhatItCouldNotDo(_ tool: PDFToolSpec, _ title: String) throws {
        let snapshot = try Self.batch([.failed(.diskFull), .failed(.diskFull)], tool: tool)
        #expect(ResultCardModel(snapshot).title == title)
    }

    // MARK: Notes

    /// The engine gives `lossyOnForms` for attachments and screen reader tags too, so the line names them all.
    @Test(arguments: [
        (PlanNote.tagsNotKept, "Tags of the other files were not kept."),
        (.lossyOnForms, "Form fields, attachments and screen reader tags may no longer work."),
        (.passwordRemoved, "The converted file won't have a password."),
        (.signaturesBroken, "Digital signatures are not valid in the new file."),
    ])
    func eachNoteHasItsLine(_ note: PlanNote, _ text: String) throws {
        let card = ResultCardModel(try Self.batch([.file("a.pdf", 1)], tool: .compress(.light), notes: [note]))
        #expect(card.notes == [text])
    }

    @Test func theIslandsListRowNamesTheFolder() throws {
        let snapshot = try Self.batch([.folder("Report Pages", files: 16, 1_200_000)], tool: .split(.every(4)))
        #expect(LinePart.joined(NotchHUDCopy.savedParts(snapshot)).hasSuffix("16 files · 1.2 MB"))
        #expect(NotchCard.face(snapshot) == .result)
    }

    /// Nothing was saved, so there is nothing to reveal or open.
    @Test func anUnchangedBatchHasTheCheckMarkAndOnlyCloses() throws {
        let snapshot = try Self.batch([.failed(.alreadyOptimal)], tool: .compress(.light))
        #expect(NotchCard.face(snapshot) == .unchanged)
        #expect(NotchFailureCard.glyph(ResultCardModel(snapshot)) == NotchSymbol.saved)
        let row = NotchHUDRow(id: .batch(snapshot.batch), title: "", detail: "", status: .unchanged)
        #expect(NotchListRow.presses(row, offersUndo: false) == [.close])
    }
}
