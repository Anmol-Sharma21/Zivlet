import Darwin
import EngineTestSupport
import Foundation
import Synchronization
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import ZivletRuntime

/// Publishing: late write errors, what stays behind, dates and names.
@Suite("A copied output is whole, and nothing of its worker's choice stays")
struct TakenOutputTests {
    private func publisher(_ change: (inout FileCalls) -> Void = { _ in }) -> Publisher {
        var calls = FileCalls.system
        calls.clone = { _, _, _ in ENOTSUP }
        change(&calls)
        return Publisher(namer: OutputNamer(), registry: .standard, calls: calls, stamp: FileStamp.readPublished)
    }

    private func staged(_ box: Sandbox) throws -> (JobRequest, StagedOutput) {
        try box.file("a.png")
        let request = try box.request("a.png", .png, to: .jpg)
        return (request, try box.staged(request, publisher: Publisher()))
    }

    /// A network share takes the bytes and says only at the end that it could not keep them.
    @Test(arguments: [(EIO, JobError.publishFailed(errno: EIO)), (ENOSPC, .diskFull), (EDQUOT, .diskFull)])
    func aLateWriteErrorFailsTheJob(code: Int32, error: JobError) throws {
        for isAtClose in [true, false] {
            let box = try Sandbox()
            let (request, output) = try staged(box)
            let publisher = publisher {
                if isAtClose {
                    $0.close = { file in
                        close(file)
                        return code
                    }
                } else {
                    $0.sync = { _ in code }
                }
            }
            #expect(throws: error) { try publisher.hold(output, for: request) }
            #expect(box.listing == [".zivlet-\(request.id)", "a.png"])
        }
    }

    @Test func anInterruptedSyncIsTriedAgainAndAVolumeWithoutItIsFine() throws {
        for codes in [[EINTR, EINTR, 0], [ENOTSUP]] {
            let box = try Sandbox()
            let (request, output) = try staged(box)
            let left = Mutex(codes)
            let publisher = publisher { $0.sync = { _ in left.withLock { $0.removeFirst() } } }
            #expect(try publisher.publish(output, for: request).byteCount == 6)
            let isUsedUp = left.withLock { $0.isEmpty }
            #expect(isUsedUp)
        }
    }

    @Test func aCloneIsNotSynced() throws {
        let box = try Sandbox()
        let (request, output) = try staged(box)
        let publisher = publisher {
            $0.clone = FileCalls.system.clone
            $0.sync = { _ in EIO }
        }
        #expect(throws: Never.self) { try publisher.publish(output, for: request) }
    }

    /// The writer's dates could be any.
    @Test(arguments: [true, false]) func aResultIsMadeNow(clones: Bool) throws {
        let box = try Sandbox()
        try box.file("a.png")
        let request = try box.request("a.png", .png, to: .jpg)
        let folder = try StagedFolder.make(for: Publisher().claimStaging(for: request))
        try ScriptedEngine.write("page", named: "Page 1.jpg", in: folder)
        let old = timespec(tv_sec: 1_000_000_000, tv_nsec: 0)
        for path in [folder.path + "/Page 1.jpg", folder.path] {
            try #require(utimensat(AT_FDCWD, path, [old, old], 0) == 0)
        }
        let output = StagedOutput(format: .jpg, url: folder, byteCount: 4, itemCount: 1)
        let published = try (clones ? Publisher() : publisher()).publish(output, for: request)
        for path in [published.url.path, published.url.path + "/Page 1.jpg"] {
            var info = stat()
            try #require(lstat(path, &info) == 0)
            #expect(time(nil) - info.st_mtimespec.tv_sec < 60 && time(nil) - info.st_birthtimespec.tv_sec < 60)
        }
    }

    @Test func aHiddenPageIsRefused() throws {
        let box = try Sandbox()
        try box.file("a.png")
        let request = try box.request("a.png", .png, to: .jpg)
        let folder = try StagedFolder.make(for: Publisher().claimStaging(for: request))
        for name in ["Page 1.jpg", ".Page 2.jpg"] { try ScriptedEngine.write("page", named: name, in: folder) }
        let output = StagedOutput(format: .jpg, url: folder, byteCount: 8, itemCount: 2)
        #expect(throws: JobError.self) { try Publisher().publish(output, for: request) }
    }

    @Test func aFolderWithFarTooManyNamesIsNotReadToItsEnd() throws {
        let box = try Sandbox()
        for name in 0..<50 { try box.file("\(name)") }
        let folder = open(box.dir.path, O_RDONLY | O_DIRECTORY)
        defer { close(folder) }
        #expect(try StagedFolder.entries(of: folder, atMost: 20).count == 20)
        #expect(try StagedFolder.entries(of: folder).count == 50)
    }
}

/// Whatever is at the two names of a job's folders is gone afterwards.
@Suite("What is left of a job's folders is removed")
struct StagingLeftoverTests {
    @Test(arguments: ["link", "file", "nothing"], ["", ".out"])
    func whateverTookAFoldersPlaceGoes(kind: String, suffix: String) throws {
        let box = try Sandbox()
        let theirs = box.dir.appending(path: "theirs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: theirs, withIntermediateDirectories: false)
        try Data("dear".utf8).write(to: theirs.appending(path: "a"))
        let workspace = try Publisher().claimStaging(for: JobID(), in: box.dir, as: .zip)
        try Data("staged".utf8).write(to: workspace.stagedFile)
        let held = try StagingDirectory.claimHeld(for: workspace.stagedFile)
        try Data("held".utf8).write(to: held.appending(path: "staged.zip"))
        let place = workspace.stagedFile.deletingLastPathComponent().path + suffix
        try FileManager.default.moveItem(atPath: place, toPath: box.dir.path + "/moved")
        switch kind {
        case "link": try #require(symlink(theirs.path, place) == 0)
        case "file": try Data("odd".utf8).write(to: URL(fileURLWithPath: place))
        default: break
        }
        #expect(OrphanReaper.removeStaging(workspace.stagedFile, volume: nil) == .removed)
        #expect(box.listing == ["moved", "theirs"])
        #expect(try String(contentsOf: theirs.appending(path: "a"), encoding: .utf8) == "dear")
    }

    @Test func aWorkerThatKeepsAddingDoesNotKeepTheApp() throws {
        let box = try Sandbox()
        for name in 0..<5 { try box.file("\(name)") }
        try FileManager.default.createDirectory(
            at: box.dir.appending(path: "x"), withIntermediateDirectories: false)
        for name in 0..<5 { try box.file("x/\(name)") }
        let folder = open(box.dir.path + "/x", O_RDONLY | O_DIRECTORY)
        let top = open(box.dir.path, O_RDONLY | O_DIRECTORY)
        defer {
            close(folder)
            close(top)
        }
        let spent = StagingRemoval.Budget(deadline: .now - .seconds(1), freeItems: 3)
        #expect(throws: JobError.publishFailed(errno: ETIMEDOUT)) { try StagingRemoval.empty(folder, budget: spent) }
        #expect(try StagedFolder.entries(of: folder).count == 2)
        try StagingRemoval.empty(top)
        #expect(box.listing.isEmpty)
    }

    /// The staging of a cancelled job is removed in its cancelled task.
    @Test func aCancelDoesNotStopTheRemoval() async throws {
        let box = try Sandbox()
        let workspace = try Publisher().claimStaging(for: JobID(), in: box.dir, as: .zip)
        try Data("staged".utf8).write(to: workspace.stagedFile)
        await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            #expect(throws: Never.self) { try Publisher().discard(workspace) }
        }.value
        #expect(box.listing.isEmpty)
    }
}

/// Where the volume has no clones, the app's copy needs room too.
@Suite("The preflight counts the second copy")
struct CopiedPreflightTests {
    private static let megabyte = DiskPreflightTests.megabyte

    @Test func aCopiedOutputNeedsRoomTwice() throws {
        let (estimate, free) = (1_000 * Self.megabyte, 2_500 * Self.megabyte)
        #expect(throws: Never.self) { try DiskPreflight.check(estimatedBytes: estimate, freeBytes: free) }
        #expect(throws: JobError.diskFull) {
            try DiskPreflight.check(estimatedBytes: estimate, freeBytes: free, isCopied: true)
        }
        try DiskPreflight.check(estimatedBytes: estimate, freeBytes: 3_012 * Self.megabyte, isCopied: true)
        #expect(DiskPreflight.outputLimit(freeBytes: 1_512 * Self.megabyte) == 1_000 * Self.megabyte)
        #expect(DiskPreflight.outputLimit(freeBytes: 1_512 * Self.megabyte, isCopied: true) == 500 * Self.megabyte)
    }

    @Test func onlyAPFSOfTheVolumesWeTestMakesClones() throws {
        #expect(VolumeFreeSpace().makesClones(at: FileManager.default.temporaryDirectory))
        let clones = try DiskImage.with(.exFAT) { VolumeFreeSpace().makesClones(at: $0) }
        #expect(clones != true)
    }
}
