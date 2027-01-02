import ArchiveTestSupport
import Darwin
import Foundation
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import EngineArchive

/// Archives made to do harm, unpacked onto the disk: nothing appears outside the job's own folder, and nothing in it
/// leads out.
@Suite struct HostileExtractTests {
    private let rig: ArchiveRig
    private let sentinel: URL

    init() throws {
        rig = try ArchiveRig()
        sentinel = try rig.dir.folder("sentinel")
        try rig.dir.file("sentinel/mine.txt", "mine")
    }

    private func expectSentinelUntouched() throws {
        #expect(try FileManager.default.contentsOfDirectory(atPath: sentinel.path) == ["mine.txt"])
        #expect(try String(contentsOf: sentinel.appending(path: "mine.txt"), encoding: .utf8) == "mine")
    }

    private func paths(_ output: StagedOutput) throws -> [String] { try DiskItem.all(in: output.url).map(\.path) }

    private func zip(_ entries: [ZipBytes.Entry]) throws -> URL { try rig.file("s.zip", ZipBytes(entries).data()) }

    @Test func namesThatLeadOutAreLeftOutAndCounted() async throws {
        let names = [
            "../sentinel/evil", "../../sentinel/evil", sentinel.path + "/evil", "C:\\evil", "..\\evil",
            "a/../../evil", "x/..namedfork/rsrc", "bell\u{7}",
        ]
        let done = try await rig.extract(
            try zip((names + ["good.txt"]).map { .init($0, Data("x".utf8)) }), .zip)
        #expect(try paths(done.output) == ["good.txt"])
        #expect(done.output.skipped == SkippedItems([.unsafeName: names.count]))
        try expectSentinelUntouched()
    }

    @Test func aFileCannotGoThroughALink() async throws {
        let source = try rig.archive(
            "s.tar", .tar(),
            [
                .symlink("out", to: sentinel.path), .file("out/evil"), .hardlink("hard", to: "/etc/passwd"),
                .hardlink("h2", to: "../sentinel/mine.txt"), .node("pipe", S_IFIFO), .node("disk", S_IFBLK),
                .node("tty", S_IFCHR),
            ])
        let done = try await rig.extract(source, .tar)
        #expect(try paths(done.output) == ["out", "out/evil"])
        #expect(done.output.skipped == SkippedItems([.link: 3, .special: 3]))
        try expectSentinelUntouched()
    }

    /// Someone puts a link in the folder while the job runs.
    @Test func aLinkPutThereIsNotFollowed() throws {
        let folder = try rig.dir.folder("staged")
        let tree = try TreeWriter(folder)
        let inside = ArchiveDestination(relativePath: "d/a", isFolder: false, permissions: 0o644)
        let first = try #require(try tree.createFile(inside))
        close(first)
        try FileManager.default.removeItem(at: folder.appending(path: "d"))
        try FileManager.default.createSymbolicLink(
            at: folder.appending(path: "d"), withDestinationURL: sentinel)
        let other = ArchiveDestination(relativePath: "e/b", isFolder: false, permissions: 0o644)
        close(try #require(try tree.createFile(other)))
        #expect(throws: JobError.self) {
            try tree.createFile(ArchiveDestination(relativePath: "d/evil", isFolder: false, permissions: 0o644))
        }
        try expectSentinelUntouched()
    }

    /// What is there already is never opened, whoever put it there.
    @Test func aTakenNameIsLeftAlone() throws {
        let folder = try rig.dir.folder("staged")
        try rig.dir.file("staged/a", "theirs")
        try rig.dir.file("staged/f", "theirs")
        let tree = try TreeWriter(folder)
        for path in ["a", "f/b"] {
            #expect(
                try tree.createFile(ArchiveDestination(relativePath: path, isFolder: false, permissions: 0o644)) == nil)
        }
        #expect(try String(contentsOf: folder.appending(path: "a"), encoding: .utf8) == "theirs")
    }

    @Test func twinsGetNumbers() async throws {
        let names = ["A.txt", "a.txt", "caf\u{E9}", "cafe\u{301}", "D/x", "d/x"]
        let done = try await rig.extract(try zip(names.map { .init($0, Data($0.utf8)) }), .zip)
        let items = try DiskItem.all(in: done.output.url)
        #expect(Set(items.compactMap(\.data)) == Set(names.map { Data($0.utf8) }))
        #expect(items.map(\.path).contains("a 2.txt") && items.map(\.path).contains("caf\u{E9} 2"))
    }

    @Test(arguments: [ArchiveWriter.Format.zip, .tar(filter: "gzip")])
    func aBombIsStoppedBeforeItFillsTheDisk(writer: ArchiveWriter.Format) async throws {
        let source = try rig.archive("bomb", writer, [.file("zeros", Data(count: 300_000_000)), .file("a")])
        let format: FormatID = if case .zip = writer { .zip } else { .gz }
        await #expect(throws: JobError.unsupportedInput(.archiveBomb)) { try await rig.extract(source, format) }
        for path in try FileManager.default.subpathsOfDirectory(atPath: rig.dir.url.path) where path.hasSuffix("/zeros")
        {
            let size = try FileManager.default.attributesOfItem(atPath: rig.url(path).path)[.size] as? Int64
            #expect((size ?? 0) < 300_000_000)
        }
        let hole = try rig.file("hole.tar", SparseTar.hole(name: "hole", size: 8_000_000_000_000))
        await #expect(throws: JobError.unsupportedInput(.archiveBomb)) { try await rig.extract(hole, .tar) }
    }

    /// Only what leads nowhere is in it: there is nothing to publish, and the card can say why.
    @Test func nothingLeftIsSaid() async throws {
        let source = try rig.archive("s.tar", .tar(), [.symlink("l", to: "x")])
        await #expect(throws: JobError.nothingToExtract(SkippedItems([.link: 1]))) {
            try await rig.extract(source, .tar)
        }
        let empty = try rig.archive("e.tar", .tar(), [])
        await #expect(throws: JobError.unsupportedInput(.archiveDamaged)) { try await rig.extract(empty, .tar) }
    }

    /// FAT knows no permissions, forbids names and has its own idea of free space.
    @Test func aFATDiskTakesWhatItCan() throws {
        let made: [String]?? = try DiskImage.with(.fat) { volume in
            let folder = volume.appending(path: "staged", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let source = try rig.archive("s.zip", .zip, [.file("d/a.txt"), .file("b"), .folder("e")])
            let flag = CancellationFlag()
            let result = try LibArchiveSession.run { () throws(JobError) in
                try ArchiveExtractor(
                    ArchiveSource(source, .zip, flag: flag), password: nil,
                    into: .init(folder: folder, published: folder, freeBytes: 10_000_000), flag: flag,
                    progress: .discard
                ).run()
            }
            #expect(result.skipped == SkippedItems())
            return result.written.map(\.relativePath)
        }
        #expect(try #require(made) == ["d/a.txt", "b", "e"])
    }

    /// What an archive holds can be removed again with macOS's own tools, and read again for a hardlink.
    @Test(arguments: DiskImage.FileSystem.allCases)
    func accentedNamesAreMadeInTheFormOtherToolsHandle(fileSystem: DiskImage.FileSystem) throws {
        let ran: Void? = try DiskImage.with(fileSystem) { volume in
            let folder = volume.appending(path: "staged", directoryHint: .isDirectory)
            #expect(AccentedNames.makeFolder(folder.path))
            let tree = try TreeWriter(folder)
            for name in AccentedNames.all + [AccentedNames.nukta] {
                let item = ArchiveDestination(
                    relativePath: "\(name) d/\(name.prefix(5))", isFolder: false, permissions: 0o644)
                close(try #require(try tree.createFile(item)))
                try tree.read(item) { _, _ in }
            }
            try tree.finishFolders()
            #expect(try AccentedNames.listing(folder).count == AccentedNames.all.count + 1)
            #expect(try AccentedNames.rmLeaves("staged", in: volume) == [])
        }
        if ran == nil { try Test.cancel("No \(fileSystem.rawValue) disk image can be made here.") }
    }
}
