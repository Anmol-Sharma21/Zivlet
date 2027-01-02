import Foundation
import TestSupport
import Testing
import ZivletCore

@testable import ZivletEngineKit

@Suite("A folder's own removal finds names in any form")
struct StoredNameTests {
    @Test(arguments: DiskImage.FileSystem.allCases)
    func whatAnotherProgramNamedIsRemoved(fileSystem: DiskImage.FileSystem) throws {
        let ran: Void? = try DiskImage.with(fileSystem) { volume in
            let folder = volume.appending(path: "f", directoryHint: .isDirectory)
            func fill() throws {
                #expect(AccentedNames.makeFolder(folder.path))
                for name in AccentedNames.all { #expect(AccentedNames.makeFile("\(folder.path)/\(name)")) }
            }
            try fill()
            try StagedFolder.remove(folder)
            try fill()
            try StagedFolder.remove(folder, only: AccentedNames.listing(folder))
            try fill()
            #expect(AccentedNames.makeFolder("\(folder.path)/\u{E9} d"))
            #expect(AccentedNames.makeFile("\(folder.path)/\u{E9} d/\u{E9}"))
            try StagedTree.remove(folder, only: StagedTree.check(folder, isHeld: true))
            try fill()
            let root = open(volume.path, O_RDONLY | O_DIRECTORY)
            defer { close(root) }
            try StagedFolder.remove(named: "f", in: root)
            #expect(try AccentedNames.listing(volume).isEmpty)
        }
        if ran == nil { try Test.cancel("No \(fileSystem.rawValue) disk image can be made here.") }
    }

    /// A page named after an accented PDF.
    @Test(arguments: DiskImage.FileSystem.allCases)
    func anItemIsMadeInTheFormOtherToolsHandle(fileSystem: DiskImage.FileSystem) throws {
        let ran: Void? = try DiskImage.with(fileSystem) { volume in
            let staging = volume.appending(path: JobWorkspace.stagingFolderPrefix + "1", directoryHint: .isDirectory)
            #expect(AccentedNames.makeFolder(staging.path))
            let folder = try StagedFolder.make(replacing: staging.appending(path: "staged.jpg"))
            for name in AccentedNames.all + [AccentedNames.nukta] {
                try StagedFolder.createItem(named: name, in: folder).close()
                #expect(try AccentedNames.rmLeaves(AccentedNames.listing(folder)[0], in: folder) == [])
                #expect(AccentedNames.makeFile(try StagedFolder.item(named: name, in: folder).path))
                #expect(try AccentedNames.rmLeaves(AccentedNames.listing(folder)[0], in: folder) == [])
            }
        }
        if ran == nil { try Test.cancel("No \(fileSystem.rawValue) disk image can be made here.") }
    }

    /// Checked against the names the job meant to write (the pages of a PDF).
    @Test(arguments: DiskImage.FileSystem.allCases)
    func aCheckedFolderHasTheNamesItWasGiven(fileSystem: DiskImage.FileSystem) throws {
        let ran: Void? = try DiskImage.with(fileSystem) { volume in
            let staging = volume.appending(path: JobWorkspace.stagingFolderPrefix + "1", directoryHint: .isDirectory)
            #expect(AccentedNames.makeFolder(staging.path))
            let folder = try StagedFolder.make(replacing: staging.appending(path: "staged.jpg"))
            let names = (AccentedNames.all + AccentedNames.swapped).map { $0 + " 1.jpg" }
            for name in names { try StagedFolder.createItem(named: name, in: folder).close() }
            #expect(try Set(StagedFolder.check(folder).names) == Set(names))
        }
        if ran == nil { try Test.cancel("No \(fileSystem.rawValue) disk image can be made here.") }
    }

    /// Decomposed, the path of the innermost folder is longer than macOS takes in one call.
    @Test(arguments: [DiskImage.FileSystem.exFAT, .fat32])
    func aCopyIsSettledAtAnyDepth(fileSystem: DiskImage.FileSystem) throws {
        let dir = try TempDir()
        let name = String(repeating: "\u{D55C}", count: 80)
        let inner = [name, name, name].joined(separator: "/")
        func fill(_ folder: URL) throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            for depth in 1...3 {
                let path = [String](repeating: name, count: depth).joined(separator: "/")
                #expect(AccentedNames.makeFolder("\(folder.path)/\(path)"))
            }
            #expect(AccentedNames.makeFile("\(folder.path)/\(inner)/\u{E9}"))
        }
        let original = dir.url.appending(path: "original", directoryHint: .isDirectory)
        try fill(original)
        let ran: Void? = try DiskImage.with(fileSystem) { volume in
            let copy = volume.appending(path: "copy", directoryHint: .isDirectory)
            try fill(copy)
            #expect(throws: Never.self) { try StoredName.settle(copy, like: original) }
        }
        if ran == nil { try Test.cancel("No \(fileSystem.rawValue) disk image can be made here.") }
    }
}
