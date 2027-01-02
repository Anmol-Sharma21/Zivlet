import Darwin
import EngineTestSupport
import Foundation
import Testing
import ZivletCore
import ZivletEngineKit

@testable import ZivletRuntime

/// What the app does with files a sandboxed worker wrote, or a hostile one left.
@Suite("Publishing what the sandboxed worker made")
struct SandboxedOutputTests {
    private static let mark = Data("0082;6b37e1aa;W;".utf8)

    private func setMark(_ url: URL) throws {
        let status = Self.mark.withUnsafeBytes {
            setxattr(url.path, Publisher.quarantineName, $0.baseAddress, $0.count, 0, 0)
        }
        try #require(status == 0)
    }

    @Test func macOSsMarkOnAWorkersFileGoesWhenTheInputHadNone() throws {
        let box = try Sandbox()
        try box.file("a.png")
        let request = try box.request("a.png", .png, to: .jpg)
        let output = try box.staged(request, publisher: Publisher())
        try setMark(output.url)
        #expect(Publisher.quarantine(of: try Publisher().publish(output, for: request).url) == nil)
    }

    @Test func theInputsOwnQuarantineReplacesIt() throws {
        let box = try Sandbox()
        try box.file("a.png")
        let own = Data("0081;00000000;Safari;".utf8)
        let request = try box.request("a.png", .png, to: .jpg, quarantine: own)
        let output = try box.staged(request, publisher: Publisher())
        try setMark(output.url)
        #expect(Publisher.quarantine(of: try Publisher().publish(output, for: request).url) == own)
    }

    /// In the App Sandbox, ImageIO names its unfinished file this way, and a worker killed meanwhile leaves it.
    @Test func anUnfinishedFileOfAKilledWorkerGoesWithTheStaging() throws {
        let box = try Sandbox()
        try box.file("a.png")
        let workspace = try Publisher().claimStaging(for: box.request("a.png", .png, to: .jpg))
        let folder = workspace.stagedFile.deletingLastPathComponent()
        try Data("x".utf8).write(to: folder.appending(path: "staged.jpg.sb-68a65e84-7FP7f4"))
        try Publisher().discard(workspace)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func aStagingFolderReplacedByALinkPublishesNothing() throws {
        let box = try Sandbox()
        try box.file("a.png")
        let request = try box.request("a.png", .png, to: .jpg)
        let output = try box.staged(request, publisher: Publisher())
        let folder = output.url.deletingLastPathComponent()
        let elsewhere = box.dir.appending(path: "private", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: folder, to: elsewhere)
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: elsewhere)
        #expect(throws: JobError.verificationFailed(StagedFile.replacedMessage)) {
            try Publisher().publish(output, for: request)
        }
        #expect(FileManager.default.fileExists(atPath: elsewhere.appending(path: "staged.jpg").path))
    }
}

@Suite("The app-made folder for a job's private copy")
struct AwayFolderTests {
    /// A staging folder that is not there counts as one on a volume that keeps nothing private.
    private let staged = URL(filePath: "/private/tmp/zivlet-none/.zivlet-\(UUID().uuidString)/staged.docx")

    @Test func theWorkerTakesTheFolderTheAppMade() throws {
        defer { try? PrivateInput.removeAway(for: staged) }
        let folder = try #require(try PrivateInput.makeAwayFolder(for: staged))
        #expect(throws: JobError.self) { try PrivateInput.makeAwayFolder(for: staged) }
        #expect(try PrivateInput.claim(for: staged, byteCount: 1).deletingLastPathComponent().path == folder.path)
        try PrivateInput.removeAway(for: staged)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func aFolderOthersCanReadIsNotTaken() throws {
        defer { try? PrivateInput.removeAway(for: staged) }
        let folder = PrivateInput.awayFolder(for: staged)
        try #require(mkdir(folder.path, 0o755) == 0)
        #expect(throws: JobError.self) { try PrivateInput.claim(for: staged, byteCount: 1) }
        #expect(throws: JobError.self) { try PrivateInput.makeAwayFolder(for: staged) }
    }

    @Test func aFolderBesideTheOutputNeedsNoOther() throws {
        let box = try Sandbox()
        try box.file("a.png")
        let workspace = try Publisher().claimStaging(for: box.request("a.png", .png, to: .jpg))
        #expect(try PrivateInput.makeAwayFolder(for: workspace.stagedFile) == nil)
    }
}
