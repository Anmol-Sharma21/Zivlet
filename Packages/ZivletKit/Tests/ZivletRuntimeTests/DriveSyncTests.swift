import Darwin
import Foundation
import Synchronization
import TestSupport
import Testing

@testable import ZivletRuntime

/// Before an original goes to the Trash its copy is saved, as surely as the drive allows.
@Suite("Saving copies on drives that do not know every way")
struct DriveSyncTests {
    private static let unsupported = [ENOTSUP, ENOTTY, EPERM, EINVAL]
    private static let broken = [EIO, ENOSPC, ENXIO, ETIMEDOUT]
    private let dir: TempDir

    init() throws { dir = try TempDir(prefix: "zivlet-sync") }

    @Test(arguments: unsupported) func itemsAreSavedOneByOneWhereTheVolumeCannotBe(code: Int32) throws {
        try dir.file("f/inner/a")
        #expect(symlink("nowhere", dir.url.appending(path: "f/link").path) == 0)
        let saved = Mutex<Set<String>>([])
        let sync = DriveSync(
            volume: { _, _ in code },
            item: { path in
                saved.withLock { _ = $0.insert(path) }
                return nil
            })
        #expect(sync.save([dir.url.appending(path: "f")]) == nil)
        let expected = ["", "/f", "/f/inner", "/f/inner/a"].map { dir.url.path + $0 }
        #expect(saved.withLock(\.self) == Set(expected))
    }

    @Test(arguments: unsupported) func aDriveThatKnowsNoWayIsTrusted(code: Int32) throws {
        let file = try dir.file("a")
        #expect(DriveSync(volume: { _, _ in code }, item: { _ in code }).save([file]) == nil)
    }

    @Test(arguments: broken) func aWriteErrorCounts(code: Int32) throws {
        let file = try dir.file("a")
        #expect(DriveSync(volume: { _, _ in code }, item: { _ in nil }).save([file]) == code)
        #expect(DriveSync(volume: { _, _ in ENOTSUP }, item: { _ in code }).save([file]) == code)
        #expect(
            DriveSync(volume: { _, flags in flags & SYNC_VOLUME_FULLSYNC != 0 ? ENOTSUP : code }, item: { _ in nil })
                .save([file]) == code)
        #expect(
            DriveSync(volume: { _, flags in flags & SYNC_VOLUME_FULLSYNC != 0 ? code : nil }, item: { _ in nil })
                .save([file]) == code)
    }

    /// By the folder they are in: a link's own path leads elsewhere.
    @Test func aVolumeIsSavedOnce() throws {
        let files = try (0..<5).map { try dir.file("\($0)") }
        let asked = Mutex<[String]>([])
        let sync = DriveSync(volume: { path, _ in
            asked.withLock { $0.append(path) }
            return nil
        })
        #expect(sync.save(files) == nil)
        #expect(asked.withLock(\.self) == [dir.url.path])
    }

    @Test func filesAndFoldersAreSavedForReal() throws {
        let file = try dir.file("f/a")
        #expect(DriveSync.saveItem(file.path) == nil && DriveSync.saveItem(dir.url.path) == nil)
        #expect(DriveSync.saveItem(file.path + "/gone") != nil)
    }
}
