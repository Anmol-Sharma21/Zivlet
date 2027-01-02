import Foundation
import Testing
import ZivletCore
import ZivletEngineKit

@testable import ZivletRuntime

@Suite("The user hears what was left out")
struct SkippedItemsCopyTests {
    private static let quiet = "Mac extras such as tags and custom icons weren't kept."

    private func notes(_ skipped: SkippedItems?...) throws -> [String] {
        let items = skipped.enumerated().map { index, skipped in
            BatchItem(
                job: JobID(), name: "\(index).zip",
                state: .succeeded(
                    PublishedOutput(
                        url: URL(fileURLWithPath: "/out/\(index)"), format: .zip, byteCount: 1, fileID: 1,
                        modified: Date(timeIntervalSince1970: 0), itemCount: 1, skipped: skipped)))
        }
        return BatchPresentation.make(
            BatchSnapshot(batch: BatchID(), target: .zip, items: items, isFinished: true)
        ).notes
    }

    @Test func theCardSaysHowManyAndWhy() throws {
        #expect(
            try notes(SkippedItems([.metadata: 2, .link: 1]))
                == ["3 items were left out: 2 Mac metadata files, 1 link."])
        #expect(try notes(SkippedItems([.special: 1])) == ["1 item was left out: 1 device or pipe."])
        #expect(
            try notes(SkippedItems([.unsafeName: 2, .longName: 2, .special: 2, .refusedByDisk: 1, .link: 2]))
                == [
                    "9 items were left out: 2 links, 2 devices or pipes, 2 unsafe names, 2 names that are too long, "
                        + "1 item the disk refused."
                ])
    }

    @Test func anArchiveWithoutItsEndMayBeIncomplete() throws {
        let one = "The archive has no end mark, so it may be incomplete."
        #expect(try notes(SkippedItems([.missingEnd: 1])) == [one])
        #expect(try notes(SkippedItems([.missingEnd: 1, .link: 1])) == ["1 item was left out: 1 link.", one])
        #expect(
            try notes(SkippedItems([.missingEnd: 2]))
                == ["2 archives have no end mark, so they may be incomplete."])
    }

    @Test func anArchiveThatGoesOnAfterItsEndSaysSo() throws {
        let one = "The archive goes on after its end mark. What follows was left out."
        #expect(try notes(SkippedItems([.trailingData: 1])) == [one])
        #expect(
            try notes(SkippedItems([.trailingData: 2]))
                == ["2 archives go on after their end marks. What follows was left out."])
    }

    @Test func aNameThatWasTakenIsToldOf() throws {
        #expect(
            try notes(SkippedItems([.renamed: 1]))
                == ["1 item's name was already taken, so it got a number. It may be the newer version."])
        #expect(
            try notes(SkippedItems([.renamed: 2]))
                == ["2 items' names were already taken, so they got a number. They may be the newer versions."])
    }

    /// What a program should look at before it deletes the archive.
    @Test func onlyWhatMayBeMissingOrWrongIsDoubt() {
        for reason in SkippedItems.Reason.allCases {
            #expect(
                SkippedItems([reason: 1]).mayBeIncomplete == ![.companion, .renamed].contains(reason), "\(reason)")
        }
        #expect(!SkippedItems().mayBeIncomplete && SkippedItems([.companion: 1, .empty: 1]).mayBeIncomplete)
    }

    @Test func moreThanZivletReadIsToldOf() throws {
        #expect(
            try notes(SkippedItems([.leadingData: 1]))
                == ["Another archive comes before this one in the same file. It was left out."])
        #expect(
            try notes(SkippedItems([.otherFileList: 1]))
                == ["This disc has another list of files that Zivlet can't read, so some files may be missing."])
    }

    @Test func filesWithoutTheirContentsAreCounted() throws {
        #expect(
            try notes(SkippedItems([.reference: 1]))
                == ["1 item was left out: 1 file that only points to another one."])
        #expect(try notes(SkippedItems([.empty: 1])) == ["1 file came out empty. Its contents may be missing."])
        #expect(try notes(SkippedItems([.empty: 2])) == ["2 files came out empty. Their contents may be missing."])
    }

    @Test func filesWithAnotherPasswordAreNamed() throws {
        #expect(
            try notes(SkippedItems([.otherPassword: 1]))
                == ["1 item was left out: 1 file that is damaged or has another password."])
        #expect(
            try notes(SkippedItems([.otherPassword: 2, .link: 1]))
                == ["3 items were left out: 1 link, 2 files that are damaged or have another password."])
    }

    /// These were kept, so they are not among what was left out.
    @Test func filesThatNobodyCouldCheckAreCountedOnTheirOwn() throws {
        #expect(try notes(SkippedItems([.unchecked: 1])) == ["1 file couldn't be checked for damage."])
        #expect(
            try notes(SkippedItems([.unchecked: 3, .link: 1]))
                == ["1 item was left out: 1 link.", "3 files couldn't be checked for damage."])
    }

    /// Nearly every ZIP made on a Mac: one quiet note, no count.
    @Test func aMacsOwnMetadataIsOneQuietNote() throws {
        #expect(try notes(SkippedItems([.companion: 412])) == [Self.quiet])
        #expect(
            try notes(SkippedItems([.companion: 2, .link: 1])) == ["1 item was left out: 1 link.", Self.quiet])
    }

    @Test func aBatchIsAddedUpAndNothingSkippedSaysNothing() throws {
        #expect(
            try notes(SkippedItems([.link: 1]), nil, SkippedItems([.link: 1])) == ["2 items were left out: 2 links."])
        #expect(try notes(nil, SkippedItems()) == [])
    }

    @Test func anArchiveOfSkippedItemsOnlyIsNotCalledDamaged() throws {
        let error = JobError.nothingToExtract(SkippedItems([.metadata: 2, .link: 1]))
        #expect(
            JobErrorCopy.copy(for: error).message
                == "Everything in this archive was left out: 2 Mac metadata files, 1 link.")
        #expect(error.logDescription == "nothingToExtract(3)")
        #expect(try JSONDecoder().decode(JobError.self, from: JSONEncoder().encode(error)) == error)
    }

    @Test func everyCountMakesAWholeSentence() {
        func message(_ skipped: SkippedItems) -> String { JobErrorCopy.copy(for: .nothingToExtract(skipped)).message }
        #expect(
            message(SkippedItems([.companion: 3])) == "This archive held only Mac metadata, so nothing was extracted.")
        #expect(message(SkippedItems()) == "Nothing in this archive could be extracted.")
        #expect(
            message(SkippedItems([.companion: 3, .link: 1])) == "Everything in this archive was left out: 1 link.")
        for reason in SkippedItems.Reason.allCases {
            #expect(!message(SkippedItems([reason: 1])).contains(": ."), "\(reason)")
        }
    }
}
