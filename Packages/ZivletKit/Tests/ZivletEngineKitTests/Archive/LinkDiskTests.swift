import Darwin
import Foundation
import Testing
import ZivletCore

@testable import ZivletEngineKit

/// The disk has the last word about a link.
@Suite struct LinkDiskTests {
    /// What the names say: a folder `d` with `f` in it, another folder `e`, and a link to each kind of step.
    private static let links = [("l", "d/f"), ("up", "d/../e"), ("through", "up/../d/f")]

    /// Which of the links the disk agrees with, once `change` has made it another one.
    private func agreed(_ change: (String) -> Void = { _ in }) throws -> [String] {
        try withScratchFolder { folder in
            var tree = LinkTree()
            #expect(mkdir(folder.path + "/d", 0o700) == 0 && mkdir(folder.path + "/e", 0o700) == 0)
            for name in ["d/f", "e/f"] { try Data("x".utf8).write(to: folder.appending(path: name)) }
            for name in ["d/f", "e/f"] { _ = tree.add(name.split(separator: "/").map(String.init), isFolder: false) }
            for (name, target) in Self.links {
                #expect(symlink(target, folder.path + "/" + name) == 0)
                _ = tree.addLink([name], to: Array(target.utf8))
            }
            #expect(tree.linksInside().count == Self.links.count)
            change(folder.path + "/")
            let root = open(folder.path, O_RDONLY | O_DIRECTORY)
            defer { close(root) }
            var disk = LinkDisk(root, tree)
            return Self.links.indices.filter { disk.agrees(on: $0) }.map { Self.links[$0].0 }
        }
    }

    @Test func itAgreesWithWhatIsThere() throws { #expect(try agreed() == ["l", "up", "through"]) }

    @Test func aFolderThatIsALinkIsNotEntered() throws {
        #expect(try agreed { rename($0 + "d", $0 + "gone") == 0 ? _ = symlink("e", $0 + "d") : () }.isEmpty)
    }

    @Test func aLinkWithAnotherTargetIsSeenAlsoFromOthers() throws {
        #expect(try agreed { unlink($0 + "up") == 0 ? _ = symlink("e", $0 + "up") : () } == ["l"])
    }

    /// `StagedTree` is what the app asks of its own copy: the names are right here, and only the disk knows better.
    @Test func theTreeIsRefusedWhenOnlyTheDiskSaysSo() throws {
        try withScratchFolder { (folder: URL) throws in
            #expect(mkdir(folder.path + "/d", 0o700) == 0 && symlink("d", folder.path + "/l") == 0)
            let contents = try StagedTree.check(folder, isHeld: true)
            #expect(contents.items.count == 2)
            #expect(throws: StagedFolder.replaced) {
                try StagedTree.check(folder, isHeld: true) {
                    _ = unlink(folder.path + "/l") == 0 && symlink("..", folder.path + "/l") == 0
                    return false
                }
            }
        }
    }

    @Test func theCheckEndsAtTheNextLinkWhenCancelled() throws {
        try withScratchFolder { (folder: URL) throws in
            #expect(mkdir(folder.path + "/d", 0o700) == 0)
            for number in 0..<5 { #expect(symlink("d", folder.path + "/l\(number)") == 0) }
            var asked = 0
            #expect(throws: JobError.cancelled) {
                try StagedTree.check(folder, isHeld: true) {
                    asked += 1
                    return asked == 3
                }
            }
            #expect(asked == 3)
        }
    }

    @Test func aFileThatIsGoneIsNoEnd() throws { #expect(try agreed { _ = unlink($0 + "d/f") } == ["up"]) }
}
