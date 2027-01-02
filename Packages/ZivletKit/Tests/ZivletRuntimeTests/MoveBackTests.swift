import Darwin
import Foundation
import TestSupport
import Testing
import ZivletCore

@testable import ZivletRuntime

/// Undo of a Move between drives: nothing the person has is ever removed for good.
@Suite("Moving an item back from another drive")
struct MoveBackTests {
    let dir: TempDir
    let records: HiddenCopyRecords

    init() throws {
        dir = try TempDir(prefix: "zivlet-back")
        records = HiddenCopyRecords(directory: dir.url.appending(path: "Copies"))
    }

    private func onVolume(_ body: (URL) throws -> Void) throws {
        guard try DiskImage.with(.hfsPlus, body) != nil else { try Test.cancel("No disk image can be made here.") }
    }

    private func file(_ url: URL, _ text: String) throws { try Data(text.utf8).write(to: url) }
    private func text(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }

    private func back(
        trash: @escaping @Sendable (URL) throws -> Void, flush: @escaping HiddenCopy.Flush = HiddenCopy.flush
    ) -> MoveBack { MoveBack(trash: trash, flush: flush, records: records, gate: TransferGate()) }

    @Test func theMovedItemGoesToTheTrashOnceTheOtherIsBack() throws {
        try onVolume { volume in
            let (moved, old) = (volume.appending(path: "a"), dir.url.appending(path: "a"))
            try file(moved, "text")
            let trashed = dir.url.appending(path: "trashed")
            try back(trash: { item in
                #expect(FileManager.default.fileExists(atPath: old.path))
                try FileManager.default.moveItem(at: item, to: trashed)
            }).move(moved, to: old)
            #expect(try text(old) == "text" && text(trashed) == "text")
            #expect(!FileManager.default.fileExists(atPath: moved.path) && records.all().isEmpty)
        }
    }

    /// Of the same size, so neither a count nor a sum shows it.
    @Test(arguments: [false, true]) func anEditMadeMeanwhileKeepsBoth(inFolder: Bool) throws {
        try onVolume { volume in
            let (moved, old) = (volume.appending(path: "a"), dir.url.appending(path: "a"))
            if inFolder { #expect(mkdir(moved.path, 0o755) == 0) }
            let edited = inFolder ? moved.appending(path: "f") : moved
            try file(edited, "old text")
            // This drive has dates in whole seconds.
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: edited.path)
            #expect(throws: MoveBack.Failure.changed) {
                try back(
                    trash: { _ in Issue.record("It has changes of the person's.") },
                    flush: { place in
                        try? Data("new text".utf8).write(to: edited)
                        return HiddenCopy.flush(place)
                    }
                ).move(moved, to: old)
            }
            #expect(try text(edited) == "new text")
            #expect(try text(inFolder ? old.appending(path: "f") : old) == "old text")
        }
    }

    @Test func aDriveWithoutATrashKeepsTheItem() throws {
        try onVolume { volume in
            let (moved, old) = (volume.appending(path: "a"), dir.url.appending(path: "a"))
            try file(moved, "text")
            #expect(throws: MoveBack.Failure.copyLeft) {
                try back(trash: { _ in throw CocoaError(.featureUnsupported) }).move(moved, to: old)
            }
            #expect(try text(old) == "text" && text(moved) == "text")
        }
    }

    /// A lost connection or power would otherwise take both.
    @Test func whatIsNotSavedForSureKeepsTheItem() throws {
        try onVolume { volume in
            let (moved, old) = (volume.appending(path: "a"), dir.url.appending(path: "a"))
            try file(moved, "text")
            #expect(throws: MoveBack.Failure.copyLeft) {
                try back(trash: { _ in Issue.record("Not saved yet.") }, flush: { _ in EIO }).move(moved, to: old)
            }
            #expect(try text(moved) == "text")
        }
    }

    @Test func aDriveIsFlushedForReal() throws {
        try onVolume { volume in
            try file(volume.appending(path: "a"), "text")
            #expect(HiddenCopy.flush([volume.appending(path: "a")]) == nil)
            #expect(HiddenCopy.flush([volume.appending(path: "gone/a")]) != nil)
        }
    }

    @Test func eachOutcomeHasItsSentence() {
        let url = URL(fileURLWithPath: "/x/a")
        func message(_ reason: UndoSkipReason) -> String {
            UndoResult(kind: .move, restored: [url], skipped: [UndoSkip(url: url, reason: reason)]).message
        }
        #expect(
            message(.changedMeanwhile)
                == "1 item moved back. 1 item changed while it was being moved back, so both copies were kept. "
                + "The one in the folder it was moved to has the newer changes.")
        #expect(
            message(.copyLeft)
                == "1 item moved back. 1 item couldn't be moved to the Trash, so it is also still in the folder it was "
                + "moved to.")
    }
}
