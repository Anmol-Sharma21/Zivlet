import Foundation
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import ZivletRuntime

/// A hidden folder that cannot be removed holds the user's files: the card says so, and where it is.
@Suite("Working files that could not be removed are told")
struct LeftBehindTests {
    enum End: CaseIterable { case saved, failed, cancelled }

    @Test(.timeLimit(.minutes(1)), arguments: End.allCases) func theCardSaysWhere(end: End) async throws {
        let box = try Sandbox()
        try box.media("photo.png")
        let started = AsyncStream.makeStream(of: Void.self)
        let engine = FakeEngine(verifyError: end == .failed ? .verificationFailed("no") : nil) {
            plan, context throws(JobError) in
            do {
                _ = try StuckFolder(in: plan.stagedFile.deletingLastPathComponent())
            } catch {
                throw .internalInvariant("no stuck folder")
            }
            started.continuation.yield()
            if end == .cancelled { try await FakeEngine.waitsForCancel(plan, context) }
        }
        let scheduler = JobScheduler(engines: [engine], records: nil)
        let service = ConversionService(scheduler: scheduler)
        let batch = await service.convert([box.dir.appending(path: "photo.png")], to: .jpg)
        if end == .cancelled {
            for await _ in started.stream { break }
            await service.cancel(batch)
        }
        var last: BatchSnapshot?
        for await snapshot in service.snapshots where snapshot.isFinished {
            last = snapshot
            if snapshot.items[0].leftBehind != nil || end != .cancelled { break }
        }
        await scheduler.waitUntilIdle()
        let hidden = try #require(box.listing.first { $0.hasPrefix(".zivlet-") })
        let folder = box.dir.appending(path: hidden, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        defer { try? StuckFolderRelease.release(in: folder) }
        let snapshot = try #require(last)
        #expect(snapshot.items[0].leftBehind?.path == folder.path)
        let notes = BatchPresentation.make(snapshot).notes
        #expect(notes.count == 1 && notes[0].contains(hidden), "\(notes)")
        #expect(await service.leftBehind().map(\.path) == [folder.path])
    }

    /// An input copied to the temporary folder, as from a network drive.
    @Test(.timeLimit(.minutes(1))) func theInputsCopyIsToldToo() async throws {
        let box = try Sandbox()
        try box.media("photo.png")
        let made = AsyncStream.makeStream(of: URL.self)
        let engine = FakeEngine { plan, _ throws(JobError) in
            let away = PrivateInput.awayFolder(for: plan.stagedFile)
            do {
                try FileManager.default.createDirectory(at: away, withIntermediateDirectories: false)
                _ = try StuckFolder(in: away)
            } catch {
                throw .internalInvariant("no stuck folder")
            }
            made.continuation.yield(away)
        }
        let scheduler = JobScheduler(engines: [engine], records: nil)
        let service = ConversionService(scheduler: scheduler)
        _ = await service.convert([box.dir.appending(path: "photo.png")], to: .jpg)
        await scheduler.waitUntilIdle()
        made.continuation.finish()
        let away = try #require(await made.stream.first { _ in true })
        defer {
            try? StuckFolderRelease.release(in: away)
            try? FileManager.default.removeItem(at: away)
        }
        #expect(!box.listing.contains { $0.hasPrefix(".zivlet-") })
        #expect(await service.leftBehind().map(\.path) == [away.path])
    }
}

enum StuckFolderRelease {
    /// What was made in a folder by `StuckFolder`, which may have been moved up by the removal.
    static func release(in folder: URL) throws {
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
            try StuckFolder(at: folder.appending(path: name)).release()
        }
    }
}
