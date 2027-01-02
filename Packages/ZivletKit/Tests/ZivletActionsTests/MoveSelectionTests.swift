import Darwin
import Foundation
import TestSupport
import Testing

@testable import ZivletActions
@testable import ZivletRuntime

/// A folder takes what is in it along, so an item selected together with a folder it lies in is not moved on its own.
@Suite("A folder selected together with something in it")
struct MoveSelectionTests {
    private let dir: TempDir
    private let destination: URL

    init() throws {
        dir = try TempDir(prefix: "zivlet-nested")
        destination = try dir.folder("dst")
        try dir.file("src/a/b/file", "text")
        try dir.file("src/ab")
    }

    private func item(_ path: String) -> URL { dir.url.appending(path: path, directoryHint: .notDirectory) }

    private func sources(_ paths: [String], _ mode: MovePlan.Mode = .move) throws -> [String] {
        try MoveSurvey().plan(items: paths.map(item), destination: destination, mode: mode).steps.map {
            $0.source.path.replacing(dir.url.standardizedFileURL.path + "/", with: "")
        }
    }

    @Test(arguments: [MovePlan.Mode.move, .copy]) func whatLiesInAnotherIsLeftOut(mode: MovePlan.Mode) throws {
        #expect(try sources(["src/a/b/file", "src/a", "src/a/b"], mode) == ["src/a"])
        #expect(try sources(["src/a/b", "src/a/b/file"], mode) == ["src/a/b"])
    }

    /// The name of one only starts with the other's.
    @Test func neighboursAreNotTakenForNested() throws {
        #expect(try sources(["src/a", "src/ab"]) == ["src/a", "src/ab"])
    }

    @Test func theSameItemTwiceIsOne() throws {
        #expect(try sources(["src/a", "src/a"]) == ["src/a"])
    }

    @Test func linksAndCaseDoNotHideIt() throws {
        #expect(symlink(item("src").path, item("way").path) == 0)
        #expect(try sources(["src/a", "way/a/b"]) == ["src/a"])
        guard access(item("SRC").path, F_OK) == 0 else { return }
        #expect(try sources(["src/a", "SRC/A/b"]) == ["src/a"])
    }

    /// A link is moved as a link, and what it leads to stays.
    @Test func aSelectedLinkTakesNothingAlong() throws {
        #expect(symlink(item("src/a").path, item("link").path) == 0)
        #expect(try sources(["link", "src/a/b"]) == ["link", "src/a/b"])
        #expect(symlink(item("dst").path, item("src/a/out").path) == 0)
        #expect(try sources(["src/a", "src/a/out"]) == ["src/a"])
    }

    /// What once went wrong: a second copy, and sentences that were not true.
    @Test func aNestedSelectionMovesOnceToAnotherDrive() async throws {
        let plan = try MoveExecutorTests.crossVolume(
            MoveSurvey().plan(items: ["src/a", "src/a/b"].map(item), destination: destination))
        let trash = try SandboxTrash(in: dir)
        let report = await MoveExecutor(
            trash: trash.trash, records: HiddenCopyRecords(directory: item("Copies"))
        ).run(plan)
        #expect(report.failures.isEmpty && report.moved.count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path) == ["a"])
    }
}
