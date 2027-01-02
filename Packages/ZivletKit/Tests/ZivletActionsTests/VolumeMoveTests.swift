import Darwin
import Foundation
import TestSupport
import Testing
import ZivletCore
import ZivletRuntime

@testable import ZivletActions

/// A folder moved to or from a USB stick, and Undo of that.
@Suite("Moves between kinds of drives and back")
struct VolumeMoveTests {
    private static let names: Set<String> = ["a.txt", "R\u{E9}sum\u{E9}.txt", "\u{915}\u{93C}\u{93F}.txt", "d"]
    private let dir: TempDir

    init() throws { dir = try TempDir(prefix: "zivlet-volumes") }

    private func withVolume(_ fileSystem: DiskImage.FileSystem, _ body: (URL) async throws -> Void) async throws {
        let mount = try dir.folder(fileSystem.rawValue)
        defer { DiskImage.detach(mount) }
        let image = dir.url.appending(path: fileSystem.rawValue + ".dmg")
        guard DiskImage.attach(fileSystem, image: image, mount: mount) else {
            try Test.cancel("No \(fileSystem.rawValue) disk image can be made here.")
        }
        try await body(mount)
    }

    /// Every item has an extended attribute, as downloaded files do: these drives keep those in `._` files.
    private func makeFolder(in place: URL) throws -> URL {
        let folder = place.appending(path: "f", directoryHint: .isDirectory)
        #expect(AccentedNames.makeFolder(folder.path))
        #expect(AccentedNames.makeFolder("\(folder.path)/d"))
        for name in Self.names.subtracting(["d"]).sorted() + ["d/b.txt"] {
            let path = (folder.path + "/" + name).decomposedStringWithCanonicalMapping
            #expect(AccentedNames.makeFile(path) && setxattr(path, "note", "x", 1, 0, 0) == 0)
        }
        #expect(setxattr("\(folder.path)/d", "note", "x", 1, 0, 0) == 0)
        return folder
    }

    private func check(_ folder: URL, sourceLocation: SourceLocation = #_sourceLocation) throws {
        #expect(try AccentedNames.writtenNames(folder) == Self.names, sourceLocation: sourceLocation)
        #expect(try AccentedNames.listing(folder.appending(path: "d")) == ["b.txt"], sourceLocation: sourceLocation)
        for name in Self.names.sorted() + ["d/b.txt"] {
            let path = (folder.path + "/" + name).decomposedStringWithCanonicalMapping
            #expect(getxattr(path, "note", nil, 0, 0, 0) == 1, "\(name)", sourceLocation: sourceLocation)
        }
    }

    /// No `._` file as an item of its own where the drive needs none.
    private func companions(_ folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix("._") }
    }

    private func moveAndUndo(_ folder: URL, to volume: URL) async throws {
        try await moveAndUndo(folder, to: volume) { try check($0) }
    }

    private func moveAndUndo(_ item: URL, to volume: URL, _ check: (URL) throws -> Void) async throws {
        let trash: MoveExecutor.Trash = { url in
            try FileManager.default.moveItem(
                at: url, to: url.deletingLastPathComponent().appending(path: "trashed"))
        }
        let executor = MoveExecutor(trash: trash)
        let report = try await executor.run(MoveSurvey().plan(items: [item], destination: volume))
        let moved = try #require(report.moved.first, "\(report.failures)")
        try check(moved.target)
        let history = UndoHistory(
            store: UndoStore(file: dir.url.appending(path: "undo.json")),
            trash: { url in
                try FileManager.default.moveItem(
                    at: url, to: url.deletingLastPathComponent().appending(path: "trashed \(UUID().uuidString)"))
            })
        let batch = BatchID()
        let stamp = try #require(moved.stamp)
        await history.record(batch, moves: [UndoMove(original: item, moved: moved.target, stamp: stamp)])
        let result = try #require(await history.undo(batch))
        #expect(result.message == "Moved back.")
        try check(item)
        #expect(try AccentedNames.listing(volume).filter { !$0.hasPrefix("trashed") }.isEmpty)
    }

    @Test(arguments: [DiskImage.FileSystem.exFAT, .fat32, .hfsPlus])
    func aFolderMovesToADriveAndBack(fileSystem: DiskImage.FileSystem) async throws {
        try await withVolume(fileSystem) { volume in
            let home = try dir.folder("home")
            let folder = try makeFolder(in: home)
            try await moveAndUndo(folder, to: volume)
            #expect(try companions(folder).isEmpty)
        }
    }

    @Test(arguments: [DiskImage.FileSystem.exFAT, .fat32, .hfsPlus])
    func aFolderMovesFromADriveAndBack(fileSystem: DiskImage.FileSystem) async throws {
        try await withVolume(fileSystem) { volume in
            try await moveAndUndo(try makeFolder(in: volume), to: try dir.folder("home"))
        }
    }

    /// Locked too: the copy on the drive is, and goes all the same.
    @Test(arguments: [DiskImage.FileSystem.exFAT, .fat32, .hfsPlus], [false, true])
    func anItemMovesBackByAnyName(fileSystem: DiskImage.FileSystem, isLocked: Bool) async throws {
        try await withVolume(fileSystem) { volume in
            for name in ["R\u{E9}sum\u{E9}", "\u{915}\u{93C}\u{93F}"] {
                let home = try dir.folder("home \(UUID().uuidString)")
                let item = home.appending(path: isLocked ? "f" : name, directoryHint: .notDirectory)
                let inside = item.path + "/" + name
                if isLocked { #expect(AccentedNames.makeFolder(item.path)) }
                #expect(AccentedNames.makeFile(isLocked ? inside : item.path))
                if isLocked { #expect(chflags(inside, UInt32(UF_IMMUTABLE)) == 0) }
                defer {
                    if isLocked { for folder in ["f", "trashed"] { chflags("\(home.path)/\(folder)/\(name)", 0) } }
                }
                try await moveAndUndo(item, to: volume) { url in
                    let names = try AccentedNames.writtenNames(url.deletingLastPathComponent())
                    #expect(names.contains(url.lastPathComponent))
                    if isLocked { #expect(try AccentedNames.writtenNames(url) == [name]) }
                }
            }
        }
    }

    @Test func aFolderMovesBetweenSticksAndBack() async throws {
        try await withVolume(.exFAT) { one in
            try await withVolume(.fat32) { other in
                try await moveAndUndo(try makeFolder(in: one), to: other)
            }
        }
    }

    /// A single item, under the name it was given and not the one the drive lists.
    @Test(arguments: [DiskImage.FileSystem.exFAT, .fat32])
    func aFileFromADriveKeepsItsName(fileSystem: DiskImage.FileSystem) async throws {
        try await withVolume(fileSystem) { volume in
            let home = try dir.folder("home")
            let name = "\u{915}\u{93C}\u{93F}.txt"
            #expect(AccentedNames.makeFile("\(volume.path)/\(name)"))
            let listed = volume.appending(path: try #require(AccentedNames.listing(volume).first))
            let report = try await MoveExecutor(trash: { _ in }).run(
                MoveSurvey().plan(items: [listed], destination: home, mode: .copy))
            #expect(report.failures.isEmpty)
            #expect(try AccentedNames.listing(home) == [name])
        }
    }

    /// Back in its old place, and on a drive without a Trash still there too: both are said, and nothing is removed.
    @Test func aCopyThatStaysIsTold() async throws {
        try await withVolume(.hfsPlus) { volume in
            let folder = volume.appending(path: "f", directoryHint: .isDirectory)
            #expect(AccentedNames.makeFolder(folder.path) && AccentedNames.makeFile(folder.path + "/a"))
            let old = try dir.folder("home").appending(path: "f", directoryHint: .isDirectory)
            let history = UndoHistory(
                store: UndoStore(file: dir.url.appending(path: "undo.json")),
                trash: { _ in throw CocoaError(.featureUnsupported) })
            let batch = BatchID()
            let stamp = try #require(FileStamp.read(folder))
            await history.record(batch, moves: [UndoMove(original: old, moved: folder, stamp: stamp)])
            let result = try #require(await history.undo(batch))
            #expect(result.restored == [old] && !result.canRetry)
            #expect(
                result.message == "1 item moved back. 1 item couldn't be moved to the Trash, so it is also still in "
                    + "the folder it was moved to.")
            #expect(try AccentedNames.listing(old) == ["a"] && AccentedNames.listing(folder) == ["a"])
            #expect(await history.undo(batch) == nil)
        }
    }
}
