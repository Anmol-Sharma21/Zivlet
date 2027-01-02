import Foundation
import TestSupport
import Testing
import ZivletActions
import ZivletCore
import ZivletRuntime

@testable import ZivletUI

@Suite("LOCK on any files: the choice, the sheet and the jobs")
@MainActor
struct LockAnyFlowTests {
    final class Submitter: ProtectSubmitting, LockAnySubmitting, @unchecked Sendable {
        var archives: [[String]] = []
        var protected: [(files: [String], spec: ProtectSpec)] = []
        var secrets: [JobSecrets] = []

        func lockAny(_ archives: [[URL]], secrets: JobSecrets) async -> BatchID {
            self.archives += archives.map { $0.map(\.lastPathComponent) }
            self.secrets.append(secrets)
            return BatchID()
        }

        func protect(_ files: [URL], spec: ProtectSpec, secrets: [URL: JobSecrets]) async -> [URL: JobState] {
            protected.append((files.map(\.lastPathComponent), spec))
            self.secrets += files.compactMap { secrets[$0] }
            return [:]
        }
    }

    private let dir: TempDir
    private let submitter = Submitter()

    init() throws { dir = try TempDir() }

    private func answer(_ choice: LockAnyChoice, restrictions: PDFRestrictions? = nil) -> PasswordAnswer {
        .secrets(
            JobSecrets(newUser: JobSecret(utf8: "abc")), sameForAll: true, restrictions: restrictions, lockAny: choice)
    }

    private func flow(_ prompter: ProtectBatchTests.FakePrompter) -> LockAnyFlow {
        LockAnyFlow(prompter: prompter, submitter: submitter)
    }

    // MARK: The planner

    @Test func pdfsMayKeepTheirFormatAndSeveralItemsMayBeSplit() {
        func offer(_ names: [String], folders: Set<String> = []) -> LockAnyOffer {
            LockAnyPlanner.offer(
                for: names.map { URL(fileURLWithPath: "/x/\($0)") },
                isFolder: { folders.contains($0.lastPathComponent) })
        }
        #expect(offer(["a.pdf"]) == LockAnyOffer(keepFormat: true, split: false))
        #expect(offer(["a.pdf", "b.PDF"]) == LockAnyOffer(keepFormat: true, split: true))
        #expect(offer(["a.pdf", "b.csv"]) == LockAnyOffer(keepFormat: false, split: true))
        #expect(offer(["a.zip"]) == LockAnyOffer(keepFormat: false, split: false))
        #expect(offer(["a.pdf"], folders: ["a.pdf"]) == LockAnyOffer(keepFormat: false, split: false))
        #expect(LockAnyOffer(keepFormat: true, split: true).initial.keepsFormat)
        #expect(LockAnyOffer(keepFormat: false, split: true).initial == LockAnyChoice())
    }

    @Test func oneArchiveOrOnePerItem() {
        let items = ["a", "b"].map { URL(fileURLWithPath: "/x/\($0)") }
        #expect(LockAnyPlanner.archives(items, LockAnyChoice()) == [items])
        #expect(LockAnyPlanner.archives(items, LockAnyChoice(onePerItem: true)) == [[items[0]], [items[1]]])
    }

    // MARK: The sheet

    @Test func theSheetsChoiceDecidesWhatElseItShows() {
        let sheet = PasswordSheetModel(
            mode: .lock, files: ["a.pdf", "b.pdf"], lockAny: LockAnyOffer(keepFormat: true, split: true))
        #expect(sheet.offersRestrictions && !sheet.offersSplit && sheet.notes.isEmpty)
        #expect(sheet.sameForAllLabel == nil && sheet.weakZipLabel == nil)
        let zip = sheet.with(lockAny: LockAnyChoice())
        #expect(!zip.offersRestrictions && zip.offersSplit && zip.notes == [.zipNamesVisible])
        #expect(zip.sameForAllLabel == nil && zip.weakZipLabel == nil)
        #expect(zip.with(lockAny: LockAnyChoice(onePerItem: true)).lockAny?.onePerItem == true)
        #expect(PasswordSheetView.controlLabels(zip, canSuggest: false).suffix(2) == ["As", "Archives"])
    }

    /// Nothing that was not offered can be chosen.
    @Test func aMixOnlyGoesIntoZips() {
        let sheet = PasswordSheetModel(mode: .lock, files: ["a.csv"], lockAny: LockAnyOffer())
        #expect(sheet.with(lockAny: LockAnyChoice(keepsFormat: true, onePerItem: true)).lockAny == LockAnyChoice())
        #expect(!sheet.offersSplit && !sheet.offersRestrictions && sheet.notes == [.zipNamesVisible])
        #expect(PasswordSheetModel(mode: .lock, files: ["a.pdf"]).lockAny == nil)
    }

    // MARK: The flow

    @Test func aMixedDropAsksOnceAndMakesOneArchive() async throws {
        let prompter = ProtectBatchTests.FakePrompter([answer(LockAnyChoice())])
        let items = [try dir.file("report.csv"), try dir.folder("Photos")]
        #expect(await flow(prompter).run(items, near: nil) == nil)
        #expect(submitter.archives == [["report.csv", "Photos"]] && submitter.protected.isEmpty)
        #expect(prompter.asked.map(\.files) == [["report.csv", "Photos"]])
        #expect(prompter.asked.first?.lockAny == LockAnyOffer(keepFormat: false, split: true))
    }

    @Test func onePerItemMakesThreeArchives() async throws {
        let prompter = ProtectBatchTests.FakePrompter([answer(LockAnyChoice(onePerItem: true))])
        let items = try ["a", "b", "c"].map { try dir.file($0) }
        _ = await flow(prompter).run(items, near: nil)
        #expect(submitter.archives == [["a"], ["b"], ["c"]])
    }

    @Test func keepFormatLocksThePDFsThemselves() async throws {
        let restrictions = PDFRestrictions(printing: .none, copying: false, editing: false)
        let prompter = ProtectBatchTests.FakePrompter([
            answer(LockAnyChoice(keepsFormat: true), restrictions: restrictions)
        ])
        _ = await flow(prompter).run([try dir.file("a.pdf"), try dir.file("b.pdf")], near: nil)
        #expect(submitter.archives.isEmpty && submitter.protected.map(\.files) == [["a.pdf", "b.pdf"]])
        #expect(submitter.protected.first?.spec.mode == .lock(restrictions))
        #expect(submitter.secrets.count == 2)
    }

    @Test func aCancelStartsNothingAndABusyWindowSaysSo() async throws {
        let file = try dir.file("a")
        #expect(await flow(.init([.cancelled])).run([file], near: nil) == nil)
        let busy = await flow(.init([.unavailable])).run([file], near: nil)
        #expect(busy == .failed(ActionCard(title: ToolWindowCoordinator.windowBusy)))
        #expect(submitter.archives.isEmpty && submitter.protected.isEmpty)
    }

    /// An archive that lacks an item of the drop is worse than none.
    @Test func anItemThatIsGoneStopsItBeforeTheSheet() async throws {
        let prompter = ProtectBatchTests.FakePrompter([answer(LockAnyChoice())])
        let gone = dir.url.appending(path: "gone.txt")
        let result = await flow(prompter).run([try dir.file("a"), gone], near: nil)
        #expect(result?.card?.title == "Only items stored on this Mac can be locked.")
        #expect(result?.card?.lines == ["gone.txt: No longer there."])
        #expect(prompter.asked.isEmpty && submitter.archives.isEmpty)
    }

    @Test func moreItemsThanOneArchiveTakesAreRefusedBeforeTheSheet() async throws {
        let prompter = ProtectBatchTests.FakePrompter([answer(LockAnyChoice())])
        let items = try (0...ArchiveCreateJob.memberCounts.upperBound).map { try dir.file("f\($0)") }
        let result = await flow(prompter).run(items, near: nil)
        #expect(result?.card?.title == "Zivlet locks up to 500 items at a time. Put them in a folder and lock that.")
        #expect(prompter.asked.isEmpty)
    }

    @Test func retryKeepsTheGroups() async throws {
        let prompter = ProtectBatchTests.FakePrompter([answer(LockAnyChoice())])
        let (a, b) = (try dir.file("a.pdf"), try dir.file("b.pdf"))
        let retry = ProtectRetry(files: [a, b], mode: .lock(nil), archives: [[a], [b]])
        _ = await flow(prompter).retry(retry, near: nil)
        #expect(submitter.archives == [["a.pdf"], ["b.pdf"]])
        #expect(prompter.asked.first?.lockAny == LockAnyOffer())
    }
}
