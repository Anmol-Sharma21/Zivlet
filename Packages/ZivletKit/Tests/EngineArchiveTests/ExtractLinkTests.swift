import ArchiveTestSupport
import Foundation
import Testing
import ZivletCore
import ZivletEngineKit

@testable import EngineArchive

/// Links that an extraction keeps: `LinkTreeTests` has the rule, these have the archives.
@Suite struct ExtractLinkTests {
    private let rig: ArchiveRig

    init() throws { rig = try ArchiveRig() }

    private func links(_ output: StagedOutput) throws -> [String: String] {
        let items = try DiskItem.all(in: output.url, inside: output.publishedItem)
        return Dictionary(uniqueKeysWithValues: items.compactMap { item in item.link.map { (item.path, $0) } })
    }

    private static let framework: [TestEntry] = [
        .symlink("A.app/F.framework/F", to: "Versions/Current/F"),
        .symlink("A.app/F.framework/Versions/Current", to: "A"),
        .file("A.app/F.framework/Versions/A/F", "code", mode: 0o755), .file("A.app/Contents/Info.plist", "x"),
    ]

    @Test(arguments: [ArchiveWriter.Format.zip, .tar(), .tar(filter: "gzip")])
    func aFrameworkComesOutWithItsLinks(writer: ArchiveWriter.Format) async throws {
        let format: FormatID = if case .zip = writer { .zip } else if case .tar(nil) = writer { .tar } else { .gz }
        let source = try rig.archive("A.\(format == .gz ? "tar.gz" : format.rawValue)", writer, Self.framework)
        let done = try await rig.extract(source, format)
        #expect(done.output.publishedItem == "A.app" && done.output.skipped == SkippedItems())
        #expect(
            try links(done.output) == [
                "A.app/F.framework/F": "Versions/Current/F", "A.app/F.framework/Versions/Current": "A",
            ])
        let through = done.output.url.appending(path: "A.app/F.framework/F")
        #expect(try String(contentsOf: through, encoding: .utf8) == "code")
        #expect(done.output.itemCount == 9)
    }

    /// The names an archive writes beside, under or after its links get no place behind one.
    @Test(arguments: ["in", "IN", "\u{200C}in"]) func nothingIsWrittenThroughALink(folder: String) async throws {
        let source = try rig.archive(
            "t.tar", .tar(),
            [
                .folder("real"), .file("real/b", "old"), .symlink("in", to: "real"), .file("\(folder)/b", "new"),
                .symlink("l", to: "real/b"), .file("l", "file"), .symlink("real/c/d", to: "../b"),
            ])
        let done = try await rig.extract(source, .tar)
        let items = Dictionary(uniqueKeysWithValues: try DiskItem.all(in: done.output.url).map { ($0.path, $0) })
        #expect(items["real/b"]?.data == Data("old".utf8) && items["\(folder)/b"]?.data == Data("new".utf8))
        #expect(items["l"]?.data == Data("file".utf8))
        #expect(try links(done.output) == ["real/c/d": "../b"])
        #expect(done.output.skipped == SkippedItems([.link: 2]), "Their names were needed for the files.")
    }

    @Test func aLinkOutOfTheOnePublishedItemIsLeftOut() async throws {
        let inside: [TestEntry] = [.file("T/a"), .symlink("T/ok", to: "a"), .symlink("T/out", to: "../T/a")]
        let alone = try await rig.extract(try rig.archive("a.zip", .zip, inside), .zip)
        #expect(alone.output.publishedItem == "T" && alone.output.skipped == SkippedItems([.link: 1]))
        #expect(try links(alone.output) == ["T/ok": "a"])
        // An "Applications" link beside an app, as on a disk image, changes nothing for the app.
        let beside = try rig.archive("b.zip", .zip, inside + [.symlink("Applications", to: "/Applications")])
        #expect(try await rig.extract(beside, .zip).output.publishedItem == "T")
        let both = try await rig.extract(try rig.archive("c.zip", .zip, inside + [.file("b")]), .zip)
        #expect(both.output.publishedItem == nil && both.output.skipped == SkippedItems())
        #expect(try links(both.output) == ["T/ok": "a", "T/out": "../T/a"])
    }

    @Test func aLinkHasItsOwnDateAndItsFileKeepsItsMode() async throws {
        let source = try rig.archive(
            "d.tar", .tar(), [.file("D/key", "x", mode: 0o600), .symlink("D/l", to: "key"), .folder("D", mode: 0o700)])
        let items = try DiskItem.all(in: try await rig.extract(source, .tar).output.url)
        let modes = Dictionary(uniqueKeysWithValues: items.map { ($0.path, $0.mode) })
        #expect(modes["D/key"] == 0o600 && modes["D"] == 0o700)
        #expect(Set(items.map(\.modified)).count == 1, "All are as old as the archive says.")
    }

    @Test func aLinkInARARStays() async throws {
        let source = try rig.file("s.rar", RAR4Writer.link("l", to: "a.txt", file: ("a.txt", Data("x".utf8))))
        let done = try await rig.extract(source, .rar)
        #expect(try links(done.output) == ["l": "a.txt"] && done.output.skipped == SkippedItems())
        let made = try await rig.convert(source, .rar, to: .zip)
        #expect(try readAll(made.output.url, as: .zip).map(\.link) == [nil, "a.txt"])
    }

    /// libarchive reads the target with the header, and has no data left to give.
    @Test func aLinkInACPIOStays() async throws {
        let source = try rig.archive("s.cpio", .cpio, [.symlink("l", to: "a"), .file("a"), .symlink("m", to: "/a")])
        let done = try await rig.extract(source, .cpio)
        #expect(try links(done.output) == ["l": "a"] && done.output.skipped == SkippedItems([.link: 1]))
    }

    @Test(arguments: [ArchiveWriter.Format.sevenZip, .iso9660]) func aLinkInOtherKindsStays(
        writer: ArchiveWriter.Format
    ) async throws {
        let format = writer == .sevenZip ? FormatID.sevenZ : .iso
        let source = try rig.archive("s.\(format.rawValue)", writer, [.file("a.txt"), .symlink("l", to: "a.txt")])
        #expect(try links(try await rig.extract(source, format).output) == ["l": "a.txt"])
    }

    private func extract(_ entries: [TestEntry], link: @escaping TreeWriter.LinkCall) throws -> (
        result: ArchiveExtractor.Result, contents: StagedTree.Contents
    ) {
        let source = try rig.archive("s.tar", .tar(), entries)
        let folder = rig.url("out")
        #expect(mkdir(folder.path, 0o700) == 0)
        let flag = CancellationFlag()
        let result = try ArchiveExtractor(
            ArchiveSource(source, .tar, flag: flag), password: nil,
            into: .init(folder: folder, published: folder, freeBytes: .max, link: link), flag: flag,
            progress: ExecutionContext().progress
        ).run()
        return (result, try StagedTree.check(folder))
    }

    /// Nothing is left of the links then, or the folder made for one would be beside the one item to publish.
    @Test(arguments: [ENOTSUP, EPERM]) func aDiskWithoutLinksGetsNoFoldersForThemEither(code: Int32) throws {
        let found = try extract([
            .file("App/a"), .symlink("App/l", to: "a"), .symlink("Other/deep/l", to: "../../App/a"),
        ]) { _, _, _ in
            errno = code
            return -1
        }
        #expect(found.contents.items.map(\.path) == ["App", "App/a"])
        #expect(found.result.skipped == SkippedItems([.link: 2]))
        #expect(try ExtractLayout.decide(written: found.result.written, skipped: found.result.skipped) == .item("App"))
    }

    /// The others stay, but for those that lead through it.
    @Test(arguments: [ENAMETOOLONG, EINVAL]) func aLinkThatTheDiskRefusesGoesAlone(code: Int32) throws {
        let found = try extract([
            .file("a/f"), .symlink("bad", to: "a"), .symlink("good", to: "a/f"), .symlink("through", to: "bad/f"),
        ]) { target, folder, name in
            guard name == "bad" else { return symlinkat(target, folder, name) }
            errno = code
            return -1
        }
        #expect(found.contents.items.map(\.path) == ["a", "a/f", "good"])
        #expect(found.result.skipped == SkippedItems([.link: 2]))
    }

    /// The disk has the last word: a link that is another one there than its names say goes, and the rest stays.
    @Test func aLinkThatTheDiskLeadsElsewhereGoesAlone() throws {
        let found = try extract([
            .file("a/f"), .file("b/f"), .symlink("good", to: "a/f"), .symlink("bad", to: "a/f"),
        ]) { target, folder, name in symlinkat(name == "bad" ? "b/f" : target, folder, name) }
        #expect(found.contents.items.map(\.path) == ["a", "a/f", "b", "b/f", "good"])
        #expect(found.result.skipped == SkippedItems([.link: 1]))
    }

    /// Crafted so that a disk takes a target for a link where the names say folder; each tuple is one on APFS or HFS+.
    @Test(arguments: [
        ("z\u{3B1}\u{307}\u{345}", "z\u{3B1}\u{307}\u{3B9}", "z\u{3B1}\u{3B9}\u{307}"),
        ("q\u{10A0}", "q\u{10D0}", "q\u{2D00}"),
    ])
    func noPublishedLinkLeavesItsItem(target: String, link: String, folder: String) async throws {
        let source = try rig.archive(
            "s.tar", .tar(),
            [
                .folder("App/a/b/c/" + folder), .symlink("App/a/b/c/" + link, to: "../../.."), .file("App/a/marker"),
                .symlink("App/innocent.txt", to: "a/b/c/\(target)/../../../marker"),
            ])
        let done = try await rig.extract(source, .tar)
        #expect(try links(done.output).keys.allSatisfy { $0 != "App/innocent.txt" })
        #expect(done.output.publishedItem == "App")
    }

    @Test func aLinkToNothingIsLeftOutOfANewArchiveToo() async throws {
        let source = try rig.archive("l.zip", .zip, [.file("a"), .symlink("b", to: "gone"), .symlink("c", to: "a")])
        let done = try await rig.convert(source, .zip, to: .tar)
        #expect(try readAll(done.output.url, as: .tar).map(\.path) == ["a", "c"])
        #expect(done.output.skipped == SkippedItems([.link: 1]))
    }
}
