import Foundation
import TestSupport
import Testing

@testable import ZivletIPC

@Suite("A grant for a file or folder")
struct FileGrantTests {
    /// As it travels.
    private func arrives(_ file: URL) throws -> String {
        let sent = try JSONEncoder().encode(FileGrant(for: file))
        return try JSONDecoder().decode(FileGrant.self, from: sent).resolved().resolvingSymlinksInPath().path
    }

    @Test func itLeadsToItsFile() throws {
        let dir = try TempDir()
        for file in [dir.url, try dir.file("in/a.txt"), URL(filePath: "/usr/lib/dyld")] {
            #expect(try arrives(file) == file.resolvingSymlinksInPath().path)
        }
    }

    /// Two sticks written from one image have one volume UUID. The drive that came second is the one that was refused.
    @Test(arguments: [DiskImage.FileSystem.exFAT, .fat32, .hfsPlus])
    func itLeadsToItsDriveWhenAnotherHasTheSameIdentity(fileSystem: DiskImage.FileSystem) throws {
        let ran: Void? = try DiskImage.withTwins(fileSystem) { first, second in
            for drive in [first, second] {
                let folder = drive.appending(path: "folder", directoryHint: .isDirectory)
                let files = ["both.txt", "\(drive == first ? 1 : 2).txt", "folder/in.txt"].map {
                    drive.appending(path: $0)
                }
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                for file in files { try Data("data".utf8).write(to: file) }
            }
            for drive in [first, second] {
                for name in ["both.txt", "\(drive == first ? 1 : 2).txt", "folder/in.txt", "folder", ""] {
                    let file = name.isEmpty ? drive : drive.appending(path: name)
                    #expect(try arrives(file) == file.resolvingSymlinksInPath().path)
                }
            }
        }
        if ran == nil { try Test.cancel("No \(fileSystem.rawValue) disk image can be made here.") }
    }

    @Test func whatIsNoGrantOrGoneLeadsNowhere() throws {
        let dir = try TempDir()
        let file = try dir.file("a.txt")
        let grant = try FileGrant(for: file)
        try FileManager.default.removeItem(at: file)
        #expect(throws: (any Error).self) { try grant.resolved() }
        #expect(throws: (any Error).self) { try FileGrant(for: file) }
    }
}
