import Foundation
import Testing
import ZivletCore

@testable import ZivletEngineKit

@Suite("Hostile archives as a whole (I-A1, pure half)")
struct ArchivePolicyPropertyTests {
    @Test(arguments: [UInt64(1), 42, 2_026])
    func tenThousandEntriesNeverLeaveTheRootAndNeverMeet(seed: UInt64) throws {
        let all = try decisions(for: HostileEntries.make(10_000, seed: seed))
        var files: Set<String> = []
        var folders: Set<String> = []
        for decision in all {
            let destination: ArchiveDestination
            switch decision {
            case .write(let place), .copy(_, let place): destination = place
            case .link, .skip: continue
            }
            let parts = destination.relativePath.utf8.split(
                separator: UInt8(ascii: "/"), omittingEmptySubsequences: false)
            #expect(parts.allSatisfy { !$0.isEmpty && !$0.elementsEqual(".".utf8) && !$0.elementsEqual("..".utf8) })
            #expect(parts.allSatisfy { $0.count <= 255 } && destination.permissions == 0o755)
            // Foundation's folding, not the policy's own key.
            let key = destination.relativePath.folding(options: .caseInsensitive, locale: nil)
            if destination.isFolder {
                folders.insert(key)
            } else {
                #expect(files.insert(key).inserted, "\(destination.relativePath) twice")
            }
        }
        #expect(files.count > 500 && files.isDisjoint(with: folders))
    }

    /// 4,000 files in one deep folder: each costs its own name, and the folders above it are folded once.
    @Test func aDeepFolderIsFoldedOnce() throws {
        let depth = 100
        let folder = (0..<depth).map { "d\($0)/" }.joined()
        var policy = ArchiveEntryPolicy(root: .sampleRoot)
        for index in 0..<4_000 { #expect(try policy.decide(.file("\(folder)f\(index)")).path != nil) }
        #expect(policy.keyCount <= 4_000 + 2 * depth)
    }

    /// The same when two deep folders take turns, and when their names are spelled in several ways.
    @Test func takingTurnsCostsNothingMore() throws {
        let depth = 100
        let folders = ["d/", "D/"].flatMap { name in
            [String(repeating: name, count: depth), "x/" + String(repeating: name, count: depth - 1)]
        }
        var policy = ArchiveEntryPolicy(root: .sampleRoot)
        for index in 0..<4_000 { _ = try policy.decide(.file("\(folders[index % 4])f\(index)")) }
        #expect(policy.keyCount <= 4_000 + 8 * depth)
    }

    /// Past this depth nothing real is packed, and each entry costs its depth.
    @Test func aPathOfTooManyFoldersIsRefused() throws {
        let deepest = String(repeating: "d/", count: ArchiveLimits.maxDepth - 1) + "x"
        #expect(try paths(.file(deepest)) == [deepest])
        #expect(try decisions(for: [.file("d/" + deepest)]) == [.skip(.tooLong)])
    }

    /// Folders that no entry names count too: one path can imply hundreds of them.
    @Test func impliedFoldersCountAsItems() throws {
        var policy = ArchiveEntryPolicy(root: .sampleRoot, maxItems: 10)
        #expect(try policy.decide(.file("a/b/c/d/e/f/g/h/x")).path != nil)
        #expect(try policy.decide(.file("a/b/c/d/e/f/g/h/y")).path != nil)
        #expect(try policy.decide(.folder("a/b")).path == "a/b")
        #expect(throws: JobError.unsupportedInput(.tooManyEntries)) { try policy.decide(.file("a/b/z")) }
        #expect(ArchiveEntryPolicy.defaultMaxItems == ArchiveLimits.maxEntries)
    }
}
