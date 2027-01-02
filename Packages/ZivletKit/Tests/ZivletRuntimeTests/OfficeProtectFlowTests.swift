import EngineOfficeCrypto
import Foundation
import OfficeTestSupport
import TestSupport
import Testing
import WorkerTestSupport
import ZivletCore
import ZivletEngineKit
import ZivletIPC
import ZivletWorkerCore

@testable import ZivletRuntime

/// Answers a PDF inspection as if every PDF were open, without qpdf.
private struct OpenPDFs: PDFInspecting {
    func preflight(_ file: URL) async -> Result<PDFPreflight, JobError> { .success(PDFPreflight(pageCount: 1)) }
}

/// The app's whole LOCK · UNLOCK path for Office files: the production engine list, with the real Office engine in
/// the loopback worker.
private struct OfficeFlowRig {
    let dir: TempDir
    let service: ConversionService

    init() throws {
        dir = try TempDir(prefix: "zivlet-office-flow")
        let worker = WorkerService(
            engines: [OfficeEngine()], pdf: OpenPDFs(), office: OfficeProbeReader(), onIdle: {})
        service = Self.service(
            WorkerSelection(
                workerBundle: try dir.folder("ZivletWorker.xpc"), verify: { _ throws(JobError) in },
                connection: WorkerConnection(transport: LoopbackTransport(service: worker))))
    }

    /// `ConversionService.standard` without its job records, which belong to the installed app.
    static func service(_ worker: WorkerSelection) -> ConversionService {
        let engines = ConversionService.standardEngines(worker: worker)
        return ConversionService(
            scheduler: JobScheduler(engines: engines, records: nil), engines: engines, worker: worker)
    }

    func file(_ name: String, _ bytes: Data) throws -> URL {
        let url = dir.url.appending(path: name)
        try bytes.write(to: url)
        return url
    }

    /// Runs one batch and gives its card.
    func card(
        _ files: [URL], _ mode: ProtectSpec.Mode, _ secrets: () -> JobSecrets
    ) async throws -> (shown: BatchPresentation, last: BatchSnapshot) {
        let given = Dictionary(uniqueKeysWithValues: files.map { ($0, secrets()) })
        async let states = service.protect(files, spec: ProtectSpec(mode: mode), secrets: given)
        var last: BatchSnapshot?
        for await snapshot in service.snapshots where snapshot.isFinished {
            last = snapshot
            break
        }
        #expect(await states.count == files.count)
        #expect(given.values.allSatisfy { $0.all.allSatisfy(\.isWiped) })
        let finished = try #require(last)
        return (BatchPresentation.make(finished), finished)
    }
}

@Suite("LOCK · UNLOCK for Office files, from the drop to the card")
struct OfficeProtectFlowTests {
    private let rig: OfficeFlowRig
    private let package = OOXMLFixtures.docx.package(.small)
    private let first = UUID().uuidString
    private let second = UUID().uuidString

    init() throws { rig = try OfficeFlowRig() }

    private func published(_ last: BatchSnapshot) throws -> URL { try #require(last.outputs.first?.url) }

    @Test func aFileIsLockedChangedAndUnlocked() async throws {
        let source = try rig.file("Report.docm", package)
        let locked = try await rig.card([source], .lock(nil)) { JobSecrets(newUser: JobSecret(utf8: first)) }
        #expect(locked.shown.title == "Locked with AES-256" && locked.shown.subtitle == "Report Locked.docm")
        #expect(locked.last.target == .docx)
        let lockedURL = try published(locked.last)
        #expect(await rig.service.inspectLocks([source, lockedURL]) == [.plain, .locked(restrictionsOnly: false)])

        let changed = try await rig.card([lockedURL], .changePassword) {
            JobSecrets(input: JobSecret(utf8: first), newUser: JobSecret(utf8: second))
        }
        #expect(changed.shown.title == "Password changed")
        let changedURL = try published(changed.last)

        // The first password opens the first file only.
        let wrong = try await rig.card([lockedURL, changedURL], .unlock) { JobSecrets(input: JobSecret(utf8: first)) }
        #expect(wrong.shown.title == "Unlocked 1 of 2 files" && wrong.shown.subtitle == "1 file not unlocked")

        let unlocked = try await rig.card([changedURL], .unlock) { JobSecrets(input: JobSecret(utf8: second)) }
        #expect(unlocked.shown.title == "Unlocked")
        #expect(try Data(contentsOf: published(unlocked.last)) == package)
    }

    @Test func eachFileThatCannotBeUnlockedSaysWhy() async throws {
        let irm = try rig.file("Managed.docx", HostileCFB.rightsManagedFile())
        #expect(await rig.service.inspectLocks([irm]) == [.refused(.drmProtected)])
        let card = try await rig.card([irm], .unlock) { JobSecrets(input: JobSecret(utf8: first)) }
        #expect(card.last.items.map(\.state) == [.failed(.drmProtected)])
        let words = [card.shown.title, card.shown.subtitle, card.shown.detail ?? ""].joined(separator: " ")
        #expect(words.contains("This file uses rights management (IRM) and can't be unlocked."), "\(words)")
    }

    @Test func alreadyLockedFilesInALockAreLeftAsTheyAre() async throws {
        let source = try rig.file("Report.docx", package)
        let locked = try await rig.card([source], .lock(nil)) { JobSecrets(newUser: JobSecret(utf8: first)) }
        let before = try Data(contentsOf: published(locked.last))
        let again = try await rig.card([published(locked.last)], .lock(nil)) {
            JobSecrets(newUser: JobSecret(utf8: second))
        }
        #expect(again.last.items.map(\.state) == [.failed(.alreadyEncrypted)])
        #expect(try Data(contentsOf: published(locked.last)) == before)
    }

    @Test func answersComeInDropOrderFromBothFamilies() async throws {
        let (a, c) = (try rig.file("a.pdf", Data("%PDF-1.7".utf8)), try rig.file("c.pdf", Data("%PDF-1.7".utf8)))
        let damaged = try rig.file("b.docx", HostileCFB.file(.directoryLoop))
        let answers = await rig.service.inspectLocks([a, damaged, c])
        #expect(answers == [.plain, .refused(.unsupportedInput(.officeDamaged)), .plain])
    }

    /// The worker refuses a whole request for one unsafe file or one file too many; here neither spoils the rest.
    @Test func oneBadFileDoesNotSpoilTheOthersAnswers() async throws {
        let plain = try rig.file("plain.docx", package)
        let link = rig.dir.url.appending(path: "link.docx")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: plain)
        let copies = (0..<WorkerRequestValidator.maximumInspections).map {
            rig.dir.url.appending(path: "copy\($0).xlsx")
        }
        for copy in copies { try FileManager.default.copyItem(at: plain, to: copy) }
        let gone = rig.dir.url.appending(path: "gone.pptx")
        let answers = await rig.service.inspectLocks([link] + copies + [gone, plain])
        #expect(answers.first == .refused(.unsupportedInput(.notAFile)))
        #expect(answers.dropFirst().dropLast(2).allSatisfy { $0 == .plain })
        #expect(answers.suffix(2) == [.refused(.unsupportedInput(.unreadable)), .plain])
    }

    /// A name the worker's path check refuses spoils only its own file's answer.
    @Test(arguments: ["docx", "pdf"])
    func aNameWithAControlCharacterSpoilsOnlyItsOwnAnswer(_ ext: String) async throws {
        let bytes = ext == "pdf" ? Data("%PDF-1.7".utf8) : package
        let files = try ["a.\(ext)", "b\u{1}.\(ext)", "c.\(ext)"].map { try rig.file($0, bytes) }
        let answers = await rig.service.inspectLocks(files)
        #expect(answers == [.plain, .refused(.unsupportedInput(.notAFile)), .plain])
    }

    /// Without a worker nothing is read in the app.
    @Test func withoutAWorkerTheEngineIsMissing() async throws {
        let unused = WorkerConnection(
            transport: LoopbackTransport(service: WorkerService(engines: [], onIdle: {})))
        let service = OfficeFlowRig.service(
            WorkerSelection(workerBundle: nil, verify: { _ in }, connection: unused))
        let file = try rig.file("a.docx", package)
        #expect(await service.inspectLocks([file]) == [.refused(.engineMissing(.office))])
        let states = await service.protect(
            [file], spec: ProtectSpec(mode: .lock(nil)),
            secrets: [file: JobSecrets(newUser: JobSecret(utf8: first))])
        #expect(states[file] == .failed(.engineMissing(.office)))
    }
}
