import Darwin
import Foundation
import TestSupport
import Testing

@testable import ZivletUI

@Suite("The command-line tool's link") struct CommandLineToolTests {
    private let dir: TempDir
    private let home: URL
    private let tool: URL
    private var link: URL { home.appending(path: ".local/bin/zivlet") }

    init() throws {
        dir = try TempDir(prefix: "zivlet-link")
        home = try dir.folder("home")
        tool = try Self.app("Zivlet.app", in: dir.url)
    }

    private static func app(_ name: String, in folder: URL) throws -> URL {
        let bin = folder.appending(path: name + "/Contents/MacOS", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let tool = bin.appending(path: "zivlet-cli")
        try Data("#!/bin/sh\n".utf8).write(to: tool)
        return tool
    }

    private func sut(_ tool: URL? = nil) -> CommandLineLink { CommandLineLink(tool: tool ?? self.tool, home: home) }

    private func target() -> String? { try? FileManager.default.destinationOfSymbolicLink(atPath: link.path) }

    @Test func installingMakesTheLinkAndItsFolder() throws {
        #expect(sut().state == .notInstalled)
        try sut().install()
        #expect(target() == tool.path && sut().state == .installed)
        try sut().install()
        #expect(target() == tool.path)
    }

    @Test func somethingElseUnderThatNameIsNeverReplacedOrRemoved() throws {
        try FileManager.default.createDirectory(
            at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        let theirs = Data("theirs".utf8)
        try theirs.write(to: link)
        #expect(sut().state == .taken)
        #expect(throws: CommandLineLink.Failure.taken) { try sut().install() }
        #expect(throws: CommandLineLink.Failure.taken) { try sut().uninstall() }
        #expect(try Data(contentsOf: link) == theirs)

        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "/usr/bin/true")
        #expect(sut().state == .taken)
        #expect(throws: CommandLineLink.Failure.taken) { try sut().install() }
        #expect(throws: CommandLineLink.Failure.taken) { try sut().uninstall() }
        #expect(target() == "/usr/bin/true")
    }

    @Test func aLinkToAnotherCopyOfZivletIsOursToMoveHere() throws {
        let old = try Self.app("Old.app", in: dir.url)
        try sut(old).install()
        #expect(sut().state == .otherCopy)
        try FileManager.default.removeItem(at: old)
        #expect(sut().state == .otherCopy)
        try sut().install()
        #expect(target() == tool.path && sut().state == .installed)
    }

    @Test func movingTheLinkToThisCopyNeverLeavesAMomentWithoutIt() async throws {
        let old = try Self.app("Old.app", in: dir.url)
        try sut(old).install()
        let path = link.path
        let watching = Task.detached {
            var missing = 0
            while !Task.isCancelled {
                var info = stat()
                if lstat(path, &info) != 0 { missing += 1 }
            }
            return missing
        }
        for _ in 0..<500 {
            try sut().install()
            try sut(old).install()
        }
        watching.cancel()
        #expect(await watching.value == 0)
        #expect(target() == old.path)
        let bin = link.deletingLastPathComponent().path
        #expect(try FileManager.default.contentsOfDirectory(atPath: bin) == ["zivlet"])
    }

    @Test func uninstallingRemovesOnlyTheLink() throws {
        try sut().install()
        try sut().uninstall()
        #expect(sut().state == .notInstalled && target() == nil)
        #expect(FileManager.default.fileExists(atPath: tool.path))
        #expect(FileManager.default.fileExists(atPath: link.deletingLastPathComponent().path))
        try sut().uninstall()
    }

    @Test(arguments: [
        "/Volumes/Zivlet/Zivlet.app/Contents/MacOS/zivlet-cli",
        "/private/var/folders/x/AppTranslocation/Y/d/Zivlet.app/Contents/MacOS/zivlet-cli",
    ]) func aCopyThatWillBeGoneIsNotLinkedTo(path: String) {
        #expect(throws: CommandLineLink.Failure.moveFirst) { try sut(URL(filePath: path)).install() }
        #expect(target() == nil)
    }

    @Test func aFolderThatCannotBeMadeIsAnError() throws {
        try Data().write(to: home.appending(path: ".local"))
        #expect(throws: CommandLineLink.Failure.failed) { try sut().install() }
    }

    @Test(arguments: [
        (".zprofile", "export PATH=\"$HOME/.local/bin:$PATH\"\n", true),
        (".config/fish/config.fish", "fish_add_path ~/.local/bin\n", true),
        (".zshrc", "  # export PATH=~/.local/bin:$PATH\n", false),
        (".zshrc", "export PATH=~/bin:$PATH\n", false),
    ]) func theShellFilesSayWhetherTheFolderIsOnPath(file: String, text: String, isThere: Bool) throws {
        let url = home.appending(path: file)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        #expect(sut().looksOnPath == isThere)
    }

    @Test func theRowInstallsSaysSoAndRemovesAgain() {
        let model = CommandLineToolModel(link: sut())
        #expect(!model.isInstalled && model.buttonTitle == "Install" && !model.needsPathHint)
        model.press()
        #expect(model.isInstalled && model.buttonTitle == "Uninstall" && model.needsPathHint)
        #expect(model.statusText == "Installed. Type zivlet --help in Terminal.")
        model.press()
        #expect(!model.isInstalled && target() == nil && model.failure == nil)
    }

    @Test func theRowSaysWhenTheNameIsTakenAndForgetsItOnceItIsNot() throws {
        try FileManager.default.createDirectory(
            at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: link)
        let model = CommandLineToolModel(link: sut())
        #expect(model.statusText == "Something else is named zivlet in ~/.local/bin. Zivlet leaves it alone.")
        #expect(!model.canPress)
        try FileManager.default.removeItem(at: link)
        model.refresh()
        #expect(model.canPress && model.statusText == "Use Zivlet in Terminal. Nothing is installed until you ask.")
    }

    @Test func aFailureIsShownInPlainWords() throws {
        try Data().write(to: home.appending(path: ".local"))
        let model = CommandLineToolModel(link: sut())
        model.press()
        #expect(model.failure == "Zivlet couldn't change ~/.local/bin. Check that you can write to that folder.")
        #expect(!model.isInstalled)
    }
}
