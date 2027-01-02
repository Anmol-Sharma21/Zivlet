import Foundation
import Testing
import ZivletCore
import ZivletEngineKit
import ZivletIPC
import ZivletRuntime

@testable import ZivletUI

/// After a drop on LOCK · UNLOCK the worker's pre-flight picks the mode: none encrypted → Lock; all → Unlock
/// (Change is a mode inside it); mixed → Lock for the plain ones, the locked ones left as they are; files that only
/// have restrictions → the owner-needed sheet.
@Suite("LOCK · UNLOCK picks its sheet from the drop")
@MainActor
struct ProtectPlannerTests {
    nonisolated static let aes = PDFEncryption.standard(
        revision: 4, version: 4, streams: .aes128, strings: .aes128, files: .aes128)
    nonisolated static let plain = PDFInspection.read(PDFPreflight(pageCount: 2))
    nonisolated static let locked = PDFInspection.read(
        PDFPreflight(pageCount: 0, encryption: aes, permissions: .all, opensWithoutPassword: false))
    nonisolated static let restricted = PDFInspection.read(
        PDFPreflight(pageCount: 2, encryption: aes, permissions: [.printLowQuality], matched: .user))
    nonisolated static let damaged = PDFInspection.refused(.unsupportedInput(.pdfDamaged))

    func urls(_ count: Int) -> [URL] { (0..<count).map { URL(fileURLWithPath: "/in/\($0).pdf") } }

    func decide(_ answers: [PDFInspection]) -> ProtectPlanner.Decision {
        ProtectPlanner.decide(Array(zip(urls(answers.count), answers.map(ProtectInspection.init))))
    }

    @Test func plainFilesAreLocked() {
        #expect(decide([Self.plain, Self.plain]) == .ask(.lock, ProtectSpec(mode: .lock(nil)), urls(2)))
    }

    @Test func lockedFilesAreUnlocked() {
        #expect(decide([Self.locked, Self.locked]) == .ask(.unlock, ProtectSpec(mode: .unlock), urls(2)))
    }

    /// A mixed drop: the plan locks the plain ones and lists the locked ones as left alone.
    @Test func aMixedDropLocksThePlainOnesAndLeavesTheLockedOnes() {
        #expect(decide([Self.plain, Self.locked]) == .ask(.lock, ProtectSpec(mode: .lock(nil)), urls(2)))
    }

    @Test func restrictionsOnlyFilesAskForTheOwnerPassword() {
        #expect(decide([Self.restricted]) == .ask(.ownerNeeded, ProtectSpec(mode: .unlock), urls(1)))
        #expect(decide([Self.restricted, Self.locked]) == .ask(.unlock, ProtectSpec(mode: .unlock), urls(2)))
    }

    @Test func refusedFilesGoAlongAndAreReportedByTheirJob() {
        #expect(decide([Self.plain, Self.damaged]) == .ask(.lock, ProtectSpec(mode: .lock(nil)), urls(2)))
        #expect(decide([Self.damaged]) == .report(ProtectSpec(mode: .unlock), urls(1)))
    }

    @Test func aPDFsPreflightSaysOnlyWhetherItIsLocked() {
        #expect(ProtectInspection(Self.plain) == .plain)
        #expect(ProtectInspection(Self.locked) == .locked(restrictionsOnly: false))
        #expect(ProtectInspection(Self.restricted) == .locked(restrictionsOnly: true))
        #expect(ProtectInspection(Self.damaged) == .refused(.unsupportedInput(.pdfDamaged)))
    }

    // MARK: Office files

    func decide(_ answers: [(String, ProtectInspection)]) -> ProtectPlanner.Decision {
        ProtectPlanner.decide(answers.map { (URL(fileURLWithPath: "/in/" + $0.0), $0.1) })
    }

    @Test func officeFilesPickTheSheetAsPDFsDo() {
        let plain = ProtectInspection(OfficeInspection.read(.plain))
        let irm = ProtectInspection(OfficeInspection.refused(.drmProtected))
        let (lock, unlock) = (ProtectSpec(mode: .lock(nil)), ProtectSpec(mode: .unlock))
        func files(_ names: String...) -> [URL] { names.map { URL(fileURLWithPath: "/in/" + $0) } }

        #expect(decide([("a.docx", plain), ("b.xlsx", plain)]) == .ask(.lock, lock, files("a.docx", "b.xlsx")))
        for protection in [OfficeProtection.agile, .standard] {
            let locked = ProtectInspection(OfficeInspection.read(protection))
            #expect(locked == .locked(restrictionsOnly: false))
            #expect(
                decide([("a.docx", locked), ("b.pptx", locked)]) == .ask(.unlock, unlock, files("a.docx", "b.pptx")))
            #expect(
                decide([("a.pdf", ProtectInspection(Self.plain)), ("b.docx", locked)])
                    == .ask(.lock, lock, files("a.pdf", "b.docx")))
        }
        #expect(decide([("a.docx", plain), ("b.docx", irm)]) == .ask(.lock, lock, files("a.docx", "b.docx")))
        #expect(decide([("b.docx", irm)]) == .report(unlock, files("b.docx")))
    }

    /// The sheet's notes depend on the kinds of file it lists, also in its second sheet and on Retry.
    /// ZIPs and PDFs in one drop are decided alike; a ZIP locked in a way Zivlet cannot open asks for nothing.
    @Test func zipsAreDecidedLikePDFs() {
        func zip(_ encrypted: Int, of count: Int = 2) -> ProtectInspection {
            ProtectInspection(
                ArchiveInspection.read(
                    ArchiveFacts(entryCount: count, filledCount: count, encryptedCount: encrypted, weakCount: 0)))
        }
        func mode(_ answers: [ProtectInspection]) -> PasswordMode? {
            guard case .ask(let mode, _, _) = ProtectPlanner.decide(Array(Swift.zip(urls(answers.count), answers)))
            else {
                return nil
            }
            return mode
        }
        let strong = ProtectInspection(ArchiveInspection.refused(.unsupportedEncryption))
        #expect(mode([zip(0), ProtectInspection(Self.plain)]) == .lock)
        #expect(mode([zip(2), ProtectInspection(Self.locked)]) == .unlock)
        #expect(mode([zip(1)]) == .unlock, "One locked file makes it a locked ZIP.")
        #expect(mode([zip(2), ProtectInspection(Self.plain)]) == .lock)
        #expect(strong == .refused(.unsupportedEncryption) && mode([strong]) == nil)
    }

    @Test func eachSheetCarriesTheFamiliesOfTheFilesItLists() {
        let files = ["a.pdf", "b.DOCX", "c.zip"].map { URL(fileURLWithPath: "/in/" + $0) }
        let sheet = ProtectSheet(mode: .lock, spec: ProtectSpec(mode: .lock(nil)), near: nil)
        #expect(sheet.request(files).families == [.pdf, .office, .zip])
        #expect(sheet.request([files[1]]).families == [.office])
    }

    @Test func aChangeAnswerTurnsUnlockIntoChange() {
        let change = JobSecrets(input: JobSecret(utf8: "old"), newUser: JobSecret(utf8: "new"))
        #expect(
            ProtectPlanner.spec(ProtectSpec(mode: .unlock), answered: change)
                == ProtectSpec(mode: .changePassword, keepRestrictions: true))
        #expect(
            ProtectPlanner.spec(ProtectSpec(mode: .unlock), answered: JobSecrets(input: JobSecret(utf8: "x")))
                == ProtectSpec(mode: .unlock))
    }

    @Test func theInspectionCarriesNoSecret() {
        let request = WorkerRequest.inspectPDFs(urls(2))
        var dumped = ""
        dump(request, to: &dumped)
        #expect(request.secrets == nil && !dumped.contains(JobSecret.redacted))
    }

    /// The whole flow with a fake inspector, prompter and submitter: the sheet's mode, the jobs, and Cancel.
    @Test func theFlowInspectsAsksAndSubmits() async {
        let prompter = ProtectBatchTests.FakePrompter([
            .secrets(JobSecrets(newUser: JobSecret(utf8: "new")), sameForAll: true)
        ])
        let submitter = ProtectBatchTests.FakeSubmitter(opensWith: [:])
        let flow = ProtectFlow(
            inspect: { files in files.map { _ in .plain } }, prompter: prompter, submitter: submitter)
        _ = await flow.run(urls(3), near: nil)
        #expect(prompter.asked.map(\.mode) == [.lock])
        #expect(submitter.submitted.map(\.count) == [3])

        let cancelling = ProtectFlow(
            inspect: { files in files.map { _ in .locked(restrictionsOnly: false) } },
            prompter: ProtectBatchTests.FakePrompter([.cancelled]),
            submitter: submitter)
        _ = await cancelling.run(urls(2), near: nil)
        #expect(submitter.submitted.count == 1, "Cancel submits nothing")
    }
}
