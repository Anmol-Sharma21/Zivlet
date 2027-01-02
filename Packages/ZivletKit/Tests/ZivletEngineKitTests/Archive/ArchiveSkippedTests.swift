import Foundation
import Testing
import ZivletCore

@testable import ZivletEngineKit

@Suite("What an extraction left out is counted")
struct ArchiveSkippedTests {
    private func skipped(_ entries: ArchiveEntry...) throws -> SkippedItems {
        var policy = ArchiveEntryPolicy(root: .sampleRoot)
        for entry in entries { _ = try policy.decide(entry) }
        _ = try policy.finishLinks(among: [])
        return policy.skipped
    }

    @Test func everyReasonIsCounted() throws {
        let long = String(repeating: "n", count: 300)
        let found = try skipped(
            .file("a"), .symlink("b", to: "a"), .symlink("c", to: "a"), .hardlink("d", to: "nowhere"),
            ArchiveEntry(path: Array("pipe".utf8), kind: .fifo), .file("../up"), .file("/abs"), .file("bad\u{7}"),
            .file(long))
        #expect(found == SkippedItems([.link: 3, .special: 1, .unsafeName: 3, .longName: 1]))
        #expect(found.total == 8)
    }

    @Test func whatIsWrittenAndTheRootAreNotCounted() throws {
        #expect(try skipped(.folder("./"), .folder("D/"), .file("D/a"), .hardlink("b", to: "D/a")).isEmpty)
    }

    /// Finder's own ZIPs hold a `__MACOSX` copy of every path that has attributes.
    @Test func metadataOfAnItemInTheArchiveIsACompanion() throws {
        let finder = try skipped(
            .folder("D/"), .file("D/a.txt"), .folder("__MACOSX/"), .folder("__MACOSX/D/"),
            .file("__MACOSX/D/._a.txt"), .file("__MACOSX/._D"))
        #expect(finder == SkippedItems([.companion: 2]))
        #expect(try skipped(.file("._a"), .file("a")) == SkippedItems([.companion: 1]), "tar writes it first")
        #expect(try skipped(.file("x/._D"), .file("x/D/a")) == SkippedItems([.companion: 1]), "an implied folder")
        #expect(try skipped(.file("._\u{301}x"), .file("\u{301}x")) == SkippedItems([.companion: 1]))
    }

    @Test func metadataOfNothingIsAFileTheUserMayMiss() throws {
        #expect(try skipped(.file("a"), .file("._b")) == SkippedItems([.metadata: 1]))
        #expect(try skipped(.file("D/a"), .file("._a")) == SkippedItems([.metadata: 1]), "in another folder")
        #expect(try skipped(.file("a"), .file("__MACOSX/a")) == SkippedItems([.metadata: 1]))
        #expect(try skipped(.file("x"), .file("._d/x")) == SkippedItems([.metadata: 1]))
    }

    @Test func anArchiveWithNothingButSkippedItemsSaysSo() throws {
        let all = SkippedItems([.link: 2])
        #expect(throws: JobError.nothingToExtract(all)) { try ExtractLayout.decide(written: [], skipped: all) }
        let finderFile = ArchiveDestination(relativePath: ".DS_Store", isFolder: false, permissions: 0o644)
        #expect(throws: JobError.nothingToExtract(all)) {
            try ExtractLayout.decide(written: [finderFile], skipped: all)
        }
        #expect(throws: JobError.unsupportedInput(.archiveDamaged)) { try ExtractLayout.decide(written: []) }
        let file = ArchiveDestination(relativePath: "a", isFolder: false, permissions: 0o644)
        #expect(try ExtractLayout.decide(written: [file], skipped: all) == .item("a"))
    }
}
