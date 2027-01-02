import Foundation
import Testing
import ZivletCore
import ZivletEngineKit

@testable import ZivletRuntime

@Suite("EXTRACT: what the card says") struct ExtractPresentationTests {
    private func snapshot(_ states: [(String, JobState)], isFinished: Bool = true) -> BatchSnapshot {
        BatchSnapshot(
            batch: BatchID(), target: .zip, isExtraction: true,
            items: states.map { BatchItem(job: JobID(), name: $0.0, state: $0.1) }, isFinished: isFinished)
    }

    private func done(_ name: String, skipped: SkippedItems? = nil) -> JobState {
        .succeeded(
            PublishedOutput(
                url: URL(fileURLWithPath: "/x/\(name)"), format: .zip, byteCount: 10, fileID: 1,
                modified: .distantPast, skipped: skipped))
    }

    @Test func itSaysWhatHappened() {
        let one = BatchPresentation.make(snapshot([("a.zip", done("a", skipped: SkippedItems([.link: 1])))]))
        #expect(one.phase == .succeeded && one.title == "Extracted" && one.subtitle == "a")
        #expect(one.notes == ["1 item was left out: 1 link."])
        let two = BatchPresentation.make(snapshot([("a.zip", done("a")), ("b.7z", done("b"))]))
        #expect(two.title == "Extracted" && two.subtitle == "2 archives")
    }

    @Test func someAndNone() {
        let damaged = JobState.failed(.unsupportedInput(.archiveDamaged))
        let some = BatchPresentation.make(snapshot([("a.zip", done("a")), ("b.zip", damaged)]))
        #expect(some.phase == .partial && some.title == "Extracted 1 of 2 archives")
        #expect(some.subtitle == "b.zip: This archive is damaged or empty.")
        let none = BatchPresentation.make(snapshot([("a.zip", damaged), ("b.zip", damaged)]))
        #expect(none.phase == .failed && none.title == "None of the 2 archives could be extracted")
        let single = BatchPresentation.make(snapshot([("a.zip", damaged)]))
        #expect(single.title == "This archive is damaged or empty." && single.subtitle == "a.zip")
        #expect(BatchPresentation.make(snapshot([("a.zip", .cancelled)])).phase == .cancelled)
    }

    @Test func whileItRuns() {
        let running = snapshot([("a.zip", .running(JobProgress(fraction: 0.5)))], isFinished: false)
        #expect(BatchPresentation.make(running).title == "Extracting")
    }

    @Test func anArchiveLockedAnotherWayNamesWhoOpensIt() {
        let sentence = "Zivlet can't open this kind of encrypted archive. The Unarchiver or Keka can."
        for name in ["a.rar", "b.7z", "c.zip"] {
            let shown = BatchPresentation.make(snapshot([(name, .failed(.unsupportedEncryption))]))
            #expect(shown.title == sentence)
        }
        #expect(JobErrorCopy.copy(for: .unsupportedEncryption, fileName: "a.pdf").message.contains("certificate"))
        #expect(JobErrorCopy.copy(for: .unsupportedEncryption).message.contains("certificate"))
    }
}
