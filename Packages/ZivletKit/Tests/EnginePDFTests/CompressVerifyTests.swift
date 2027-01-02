import EngineTestSupport
import Foundation
import Synchronization
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import EnginePDF

/// PDFKit redraws every page for a lossy level, so verify compares each page with the input's.
@Suite("A compressed PDF is held to every page of its input")
struct CompressVerifyTests {
    @Test(arguments: LostContent.allCases)
    func whatOnePageLostIsNoticed(lost: LostContent) async throws {
        let rig = try PDFToolRig()
        let source = try PDFFixtures.contents(in: rig.dir.url)
        let plan = try await rig.prepare(.compress(.light), source)
        let folder = rig.workspace.stagedFile.deletingLastPathComponent()
        let staged = try PDFFixtures.contents(in: folder, name: "staged.pdf", without: lost)

        let failure: PDFVerifyFailure =
            switch lost {
            case .secondPagesText, .mostOfTheText: .text
            case .secondPagesLink, .secondPagesNote, .linkTarget, .linkAddress: .annotations
            case .innerBookmark: .outline
            }
        await #expect(throws: JobError.verificationFailed(failure.message)) {
            try await rig.engine.verify(output(staged), plan: plan, secrets: nil)
        }
    }

    /// What PDFKit itself writes passes, so the check is no stricter than the tool it checks.
    @Test(arguments: [QuartzCompressor.Setting.light, .strong])
    func whatPDFKitRedrawsPasses(setting: QuartzCompressor.Setting) async throws {
        let rig = try PDFToolRig()
        let source = try PDFFixtures.contents(in: rig.dir.url)
        let plan = try await rig.prepare(.compress(.light), source)
        try FileManager.default.removeItem(at: rig.workspace.stagedFile)
        try QuartzCompressor.write(source, password: nil, setting, to: rig.workspace.stagedFile)
        try await rig.engine.verify(output(rig.workspace.stagedFile), plan: plan, secrets: nil)
    }

    /// A step's budget is for one page, however many there are.
    @Test func eachPageIsAStepOfItsOwn() async throws {
        let recorder = PDFWatchdogTests.Recorder()
        let rig = try PDFToolRig(engine: PDFEngine(watchdog: recorder.watchdog))
        let source = try PDFFixtures.plain(in: rig.dir.url, pages: 12)
        let plan = try await rig.prepare(.compress(.light), source)
        try FileManager.default.removeItem(at: rig.workspace.stagedFile)
        try FileManager.default.copyItem(at: source, to: rig.workspace.stagedFile)
        recorder.events.withLock { $0 = [] }

        try await rig.engine.verify(output(rig.workspace.stagedFile), plan: plan, secrets: nil)

        let steps = recorder.events.withLock { $0 }.count { $0 != .disarmed }
        #expect(steps > 2 * 12)
    }

    @Test(arguments: [
        (100, 100, true), (100, 90, true), (100, 89, false), (100, 120, true), (1, 0, false), (0, 0, true),
    ])
    func aPageMayReadALittleDifferently(before: Int, after: Int, passes: Bool) {
        let lost = PDFPageContents(characters: after).lost(from: PDFPageContents(characters: before))
        #expect((lost == nil) == passes)
    }

    @Test(arguments: [(1, [0]), (3, [0, 1, 2]), (200, Array(0..<200))])
    func everyPageOfAShortFileIsRead(count: Int, pages: [Int]) {
        #expect(PDFPageContents.textPages(of: count) == pages)
    }

    @Test func aLongFileIsReadFromEndToEnd() {
        let pages = PDFPageContents.textPages(of: 20_000)
        #expect(pages.count == PDFPageContents.mostTextPages && pages.first == 0 && pages.last == 19_999)
        #expect(pages == pages.sorted() && Set(pages).count == pages.count)
    }

    private func output(_ url: URL) -> StagedOutput {
        StagedOutput(format: .pdf, url: url, byteCount: PDFEngine.size(of: url))
    }
}
