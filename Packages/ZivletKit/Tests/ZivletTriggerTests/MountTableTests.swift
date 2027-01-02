import Foundation
import Testing

@testable import ZivletTrigger

@Suite("Which volume a path is on, without touching it")
struct MountTableTests {
    private static let usual = [
        MountTable.Mount(path: "/", isLocal: true), .init(path: "/System/Volumes/Data", isLocal: true),
        .init(path: "/dev", isLocal: true),
    ]

    private func shares(_ path: String, _ mounts: [MountTable.Mount], home: String = "/Users/me") -> Bool {
        MountTable(mounts: Self.usual + mounts).isOnLocalVolume(
            of: URL(fileURLWithPath: home), URL(fileURLWithPath: path))
    }

    @Test func aFileOnTheHomeFoldersOwnVolumeIs() {
        #expect(shares("/Users/me/work/a.pdf", []))
        #expect(shares("/Users/Shared/a.pdf", []))
        #expect(shares("/Users/me/work/a.pdf", [.init(path: "/Users/me/wor", isLocal: false)]), "another name")
        #expect(shares("/Users/me/work/a.pdf", [.init(path: "/Volumes/NAS", isLocal: false)]))
        #expect(shares("/Users/me/a.pdf", [.init(path: "/Users/me", isLocal: true)]), "a home folder of its own")
    }

    /// The table names a mount point in the Data volume, or the path through `/Users` that leads to the same place.
    @Test(arguments: [
        "/Users/me/work", "/Users/me/work/nas", "/System/Volumes/Data/Users/me/work", "/users/ME/Work",
        "/System/Volumes/Data/Users/me/work/nas",
    ])
    func aFileBelowAnotherMountIsNot(mount: String) {
        for isLocal in [true, false] {
            #expect(!shares("/Users/me/work/nas/a.pdf", [.init(path: mount, isLocal: isLocal)]))
        }
    }

    @Test func aHomeFolderOnTheNetworkIsNotLocal() {
        #expect(!shares("/Users/me/a.pdf", [.init(path: "/Users/me", isLocal: false)]))
        #expect(!shares("/Users/Shared/a.pdf", [.init(path: "/Users/me", isLocal: true)]))
    }

    @Test func anEmptyTableAllowsNothing() {
        let file = URL(fileURLWithPath: "/Users/me/a.pdf")
        #expect(!MountTable(mounts: []).isOnLocalVolume(of: URL(fileURLWithPath: "/Users/me"), file))
    }

    @Test func theMacsOwnTableIsRead() throws {
        #expect(try #require(MountTable.current()).mounts.contains { $0.path == "/" && $0.isLocal })
    }
}
