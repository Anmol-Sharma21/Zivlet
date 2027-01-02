import Darwin
import Foundation
import TestSupport
import Testing
import ZivletCore

@testable import ZivletActions
@testable import ZivletRuntime

/// A symbolic link goes to another drive and back as the link it is, wherever it leads.
@Suite("Links moved between drives")
struct LinkMoveTests {
    private let dir: TempDir

    init() throws { dir = try TempDir(prefix: "zivlet-links") }

    private func target(_ link: URL) -> String? {
        try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)
    }

    private func mode(_ link: URL) -> mode_t {
        var info = stat()
        return lstat(link.path, &info) == 0 ? info.st_mode & 0o777 : 0
    }

    private func onVolume(_ fileSystem: DiskImage.FileSystem, _ body: (URL) async throws -> Void) async throws {
        let mount = try dir.folder("volume")
        defer { DiskImage.detach(mount) }
        guard DiskImage.attach(fileSystem, image: dir.url.appending(path: "image.dmg"), mount: mount) else {
            try Test.cancel("No \(fileSystem.rawValue) disk image can be made here.")
        }
        try await body(mount)
    }

    private let trash: MoveExecutor.Trash = { url in
        try FileManager.default.moveItem(
            at: url, to: url.deletingLastPathComponent().appending(path: "trashed \(UUID().uuidString)"))
    }

    /// Moves the items and takes that back; `check` sees them in both places.
    private func moveAndUndo(_ items: [URL], to volume: URL, _ check: (URL) -> Void) async throws {
        let records = HiddenCopyRecords(directory: dir.url.appending(path: "Copies"))
        let plan = try MoveSurvey().plan(items: items, destination: volume)
        let report = await MoveExecutor(trash: trash, records: records).run(plan)
        #expect(report.failures.map(\.userMessage) == [] && report.moved.count == items.count)
        for item in report.moved { check(item.target) }
        let history = UndoHistory(
            store: UndoStore(file: dir.url.appending(path: "undo.json")), trash: trash, records: records)
        let batch = BatchID()
        let moves = report.moved.compactMap { item in
            item.stamp.map { UndoMove(original: item.source, moved: item.target, stamp: $0, modes: item.modes) }
        }
        #expect(moves.count == items.count)
        await history.record(batch, moves: moves)
        #expect(await history.undo(batch)?.message == "Moved back.")
        for item in items { check(item) }
    }

    @Test(arguments: [DiskImage.FileSystem.hfsPlus, .exFAT, .fat32])
    func aLinkGoesToADriveAndBack(fileSystem: DiskImage.FileSystem) async throws {
        try dir.file("home/file")
        try dir.file("home/folder/inside")
        let links = ["dangling": "nowhere/at all", "toFile": "file", "toFolder": "folder"]
        let home = dir.url.appending(path: "home")
        for (name, target) in links { #expect(symlink(target, home.appending(path: name).path) == 0) }
        try await onVolume(fileSystem) { volume in
            let items = links.keys.sorted().map { home.appending(path: $0, directoryHint: .notDirectory) }
            try await moveAndUndo(items, to: volume) { link in
                #expect(target(link) == links[link.lastPathComponent])
            }
        }
        #expect(items(in: home).contains("file") && items(in: home.appending(path: "folder")) == ["inside"])
    }

    private func items(in folder: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    }

    /// Of a link alone and of one in a folder.
    @Test(arguments: [DiskImage.FileSystem.exFAT, .fat32])
    func aLinkComesBackWithItsPermissions(fileSystem: DiskImage.FileSystem) async throws {
        try dir.file("home/folder/file")
        let home = dir.url.appending(path: "home")
        let links = ["alone", "folder/link"].map { home.appending(path: $0, directoryHint: .notDirectory) }
        for link in links { #expect(symlink("file", link.path) == 0 && lchmod(link.path, 0o755) == 0) }
        try await onVolume(fileSystem) { volume in
            try await moveAndUndo([links[0], home.appending(path: "folder")], to: volume) { _ in }
        }
        for link in links { #expect(mode(link) == 0o755) }
    }
}
