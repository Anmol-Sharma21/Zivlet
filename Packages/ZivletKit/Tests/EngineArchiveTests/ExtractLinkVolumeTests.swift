import ArchiveTestSupport
import Darwin
import Foundation
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import EngineArchive

/// Links with accented names on drives that list a name in another form than it was written in (`StoredName`): one that is
/// taken away again must be found there, and so must a folder made only for it.
@Suite(.serialized) struct ExtractLinkVolumeTests {
    private static let accented = "\u{E9}t\u{E9}"

    @Test(arguments: [DiskImage.FileSystem.exFAT, .fat32])
    func accentedLinksAndTheirFoldersAreTakenAwayAgain(fileSystem: DiskImage.FileSystem) throws {
        let rig = try ArchiveRig()
        let name = Self.accented
        let source = try rig.archive(
            "s.tar", .tar(),
            [
                .file("\(name)/f", "a"), .file("b/f", "b"), .symlink("good \(name)", to: "\(name)/f"),
                .symlink("bad \(name)", to: "\(name)/f"), .symlink("only \(name)/\(name)/bad", to: "../../b/f"),
            ])
        let found = try DiskImage.with(fileSystem) { volume in
            let flag = CancellationFlag()
            let result = try ArchiveExtractor(
                ArchiveSource(source, .tar, flag: flag), password: nil,
                into: .init(folder: volume, published: volume, freeBytes: .max, link: Self.misleadTheBadOnes),
                flag: flag, progress: ExecutionContext().progress
            ).run()
            let names = try FileManager.default.contentsOfDirectory(atPath: volume.path).filter { !$0.hasPrefix(".") }
            return (result.skipped, Set(names))
        }
        let (skipped, names) = try #require(found, "No \(fileSystem.rawValue) image could be made.")
        #expect(names == [name, "b", "good \(name)"])
        #expect(skipped == SkippedItems([.link: 2]))
    }

    /// Of the Hindi "fi" in "film" these drives list the vowel sign before the dot, which is another text. Composed, or not.
    @Test(
        arguments: [DiskImage.FileSystem.exFAT, .fat32, .hfsPlus],
        ["\u{95E}\u{93F}\u{932}\u{94D}\u{92E}", "\u{92B}\u{93C}\u{93F}\u{932}\u{94D}\u{92E}"])
    func aLinkByAHindiNameStays(fileSystem: DiskImage.FileSystem, film: String) throws {
        let rig = try ArchiveRig()
        let source = try rig.archive(
            "s.tar", .tar(),
            [
                .file("T/\(film)/x", "a"), .symlink("T/to", to: "\(film)/x"), .symlink("T/\(film) 2", to: "\(film)/x"),
                .symlink("T/through", to: "\(film) 3/x"), .symlink("T/\(film) 3", to: film),
            ])
        let found = try DiskImage.with(fileSystem) { volume in
            let flag = CancellationFlag()
            let folder = volume.appending(path: "out")
            #expect(mkdir(folder.path, 0o700) == 0)
            let result = try ArchiveExtractor(
                ArchiveSource(source, .tar, flag: flag), password: nil,
                into: .init(folder: folder, published: folder, freeBytes: .max), flag: flag,
                progress: ExecutionContext().progress
            ).run()
            #expect(result.skipped == SkippedItems())
            let checked = try StagedTree.check(folder, publishing: "T")
            for link in ["to", "\(film) 2", "through"] {
                let data = try Data(contentsOf: folder.appending(path: "T/\(link)"))
                #expect(data == Data("a".utf8), "\(link)")
            }
            return checked.items.count
        }
        #expect(try #require(found, "No \(fileSystem.rawValue) image could be made.") == 7)
    }

    /// These drives list "x\u{F022}" as "x:", which no link that is written may depend on.
    @Test(arguments: [DiskImage.FileSystem.exFAT, .fat32])
    func linksByStandInsAreLeftOutAndTheRestComesOut(fileSystem: DiskImage.FileSystem) throws {
        let rig = try ArchiveRig()
        let source = try rig.archive(
            "s.tar", .tar(),
            [
                .file("T/x\u{F022}/f", "a"), .file("T/y:/f ", "b"), .file("T/\u{F029}_x", "c"),
                .symlink("T/to", to: "x\u{F022}/f"), .symlink("T/l\u{F028}", to: "y:/f "),
                .symlink("T/ok", to: "y:/f "),
            ])
        let found = try DiskImage.with(fileSystem) { volume in
            let folder = volume.appending(path: "out")
            #expect(mkdir(folder.path, 0o700) == 0)
            let flag = CancellationFlag()
            let result = try ArchiveExtractor(
                ArchiveSource(source, .tar, flag: flag), password: nil,
                into: .init(folder: folder, published: folder, freeBytes: .max), flag: flag, progress: .discard
            ).run()
            #expect(result.skipped == SkippedItems([.link: 2, .metadata: 1]))
            #expect(try Data(contentsOf: folder.appending(path: "T/ok")) == Data("b".utf8))
            return try StagedTree.check(folder, publishing: "T").items.count
        }
        #expect(try #require(found, "No \(fileSystem.rawValue) image could be made.") == 6)
    }

    /// Made there, they would be a second "." or "..", or a name that is not found again.
    @Test(arguments: [DiskImage.FileSystem.exFAT, .fat32])
    func namesThatTheDriveWouldLoseAreLeftOut(fileSystem: DiskImage.FileSystem) throws {
        let rig = try ArchiveRig()
        let lost = ["\u{F029}", "\u{F029}\u{F029}", "\u{F029}.namedfork", "\u{F000}", "q\u{F02A}"]
        let source = try rig.archive(
            "s.tar", .tar(), [.file("T/ok")] + lost.map { .file("T/\($0)/f") } + lost.map { .folder("T/\($0)/d") })
        let found = try DiskImage.with(fileSystem) { volume in
            let folder = volume.appending(path: "out")
            #expect(mkdir(folder.path, 0o700) == 0)
            let flag = CancellationFlag()
            let result = try ArchiveExtractor(
                ArchiveSource(source, .tar, flag: flag), password: nil,
                into: .init(folder: folder, published: folder, freeBytes: .max), flag: flag, progress: .discard
            ).run()
            #expect(result.skipped == SkippedItems([.unsafeName: 2 * lost.count]))
            #expect(try StagedTree.check(folder, publishing: "T").items.map(\.path) == ["T", "T/ok"])
            return unlink(folder.path + "/T/ok") == 0 ? rmdir(folder.path + "/T") : errno
        }
        #expect(try #require(found, "No \(fileSystem.rawValue) image could be made.") == 0, "Nothing unseen is in it.")
    }

    /// Cancelled while the last link is made, so that only the questions to the disk are left.
    @Test func cancellingEndsTheQuestionsToTheDisk() throws {
        let rig = try ArchiveRig()
        let source = try rig.archive("s.tar", .tar(), [.file("T/a"), .symlink("T/l", to: "a")])
        let (folder, flag) = (rig.dir.url.appending(path: "out"), CancellationFlag())
        #expect(mkdir(folder.path, 0o700) == 0)
        let target = ArchiveExtractor.Target(
            folder: folder, published: folder, freeBytes: .max,
            link: { target, folder, name in
                flag.cancel()
                return symlinkat(target, folder, name)
            })
        #expect(throws: JobError.cancelled) {
            try ArchiveExtractor(
                ArchiveSource(source, .tar, flag: flag), password: nil, into: target, flag: flag, progress: .discard
            ).run()
        }
    }

    private static func misleadTheBadOnes(_ target: String, _ folder: Int32, _ name: String) -> Int32 {
        symlinkat(name.hasPrefix("bad") ? "b" : target, folder, name)
    }
}
