import Darwin
import Foundation
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import ZivletRuntime

/// FAT and exFAT refuse `RENAME_EXCL` since macOS 27.2, so these run on a real FAT disk image; where the runner has
/// no disk images they end early.
@Suite struct ExclusiveRenameTests {
    private let box: Sandbox
    private let mount: URL

    init() throws {
        box = try Sandbox()
        mount = box.dir.appending(path: "mnt", directoryHint: .isDirectory)
    }

    private func onFAT(_ body: () throws -> Void) rethrows {
        guard DiskImage.attachFAT(image: box.dir.appending(path: "fat.dmg"), mount: mount) else { return }
        defer { DiskImage.detach(mount) }
        try body()
    }

    private func write(_ name: String, _ text: String) throws -> URL {
        let url = mount.appending(path: name)
        try Data(text.utf8).write(to: url)
        return url
    }

    @Test func aFileIsRenamedToAFreeNameOnFAT() throws {
        try onFAT {
            let source = try write("a.txt", "mine")
            let target = mount.appending(path: "b.txt")
            #expect(ExclusiveRename.rename(source, to: target) == nil)
            #expect(try String(contentsOf: target, encoding: .utf8) == "mine")
            #expect(!FileManager.default.fileExists(atPath: source.path))
        }
    }

    @Test func aTakenNameIsNeverReplacedOnFAT() throws {
        try onFAT {
            let source = try write("a.txt", "mine")
            let target = try write("b.txt", "theirs")
            #expect(ExclusiveRename.rename(source, to: target) == EEXIST)
            #expect(try String(contentsOf: target, encoding: .utf8) == "theirs")
            #expect(try String(contentsOf: source, encoding: .utf8) == "mine")
        }
    }

    @Test func aFolderKeepsItsContentsOnFAT() throws {
        try onFAT {
            let source = mount.appending(path: "folder", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
            _ = try write("folder/a.txt", "inside")
            let target = mount.appending(path: "renamed", directoryHint: .isDirectory)
            #expect(ExclusiveRename.rename(source, to: target) == nil)
            #expect(try String(contentsOf: target.appending(path: "a.txt"), encoding: .utf8) == "inside")
        }
    }

    @Test func aMissingSourceLeavesNoPlaceholderOnFAT() {
        onFAT {
            let target = mount.appending(path: "b.txt")
            #expect(ExclusiveRename.rename(mount.appending(path: "gone.txt"), to: target) == ENOENT)
            #expect(!FileManager.default.fileExists(atPath: target.path))
        }
    }

    @Test func aConversionIsPublishedOnFATWithTheCounterRule() throws {
        try onFAT {
            _ = try write("a.jpg", "theirs")
            _ = try write("a.png", "data")
            let publisher = Publisher()
            let input = try InputItem(
                url: mount.appending(path: "a.png"), format: .png, byteCount: 4, quarantine: nil)
            let request = try JobRequest(input: input, operation: .convert(.jpg), destination: mount)
            let output = try publisher.publish(box.staged(request, publisher: publisher), for: request)
            #expect(output.url.lastPathComponent == "a 2.jpg")
            #expect(try String(contentsOf: output.url, encoding: .utf8) == "output")
            #expect(try String(contentsOf: mount.appending(path: "a.jpg"), encoding: .utf8) == "theirs")
        }
    }
}
