import ArchiveTestSupport
import Foundation
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

/// Names that share one file in a "newc" cpio: only the last has the contents, and the ones before it are written with a
/// size of zero.
@Suite struct CpioLinkTests {
    private static let body = Data.noise(70_000)
    private static let shared: [CpioWriter.Entry] = [
        .init("a", inode: 7, links: 3), .init("other", Data("x".utf8), inode: 8), .init("d/b", inode: 7, links: 3),
        .init("c", body, inode: 7, links: 3),
    ]
    private static let contents = ["a": body, "other": Data("x".utf8), "d/b": body, "c": body]

    private let rig: ArchiveRig

    init() throws { rig = try ArchiveRig() }

    private func files(_ folder: URL) throws -> [String: Data] {
        let items = try DiskItem.all(in: folder).filter { $0.path != "d" }
        return Dictionary(uniqueKeysWithValues: items.map { ($0.path, $0.data ?? Data()) })
    }

    @Test(arguments: [true, false]) func everyNameGetsTheContents(hasChecksums: Bool) async throws {
        let source = try rig.file("s.cpio", CpioWriter.archive(Self.shared, hasChecksums: hasChecksums))
        let done = try await rig.extract(source, .cpio)
        #expect(try files(done.output.url) == Self.contents)
        #expect(done.output.skipped == SkippedItems())
    }

    /// As people make them: `ln a b; ls | cpio -o -H newc`.
    @Test func soItIsInOneFromTheSystemsCpio() async throws {
        let folder = rig.url("in")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Self.body.write(to: folder.appending(path: "a"))
        for name in ["b", "c"] {
            try FileManager.default.linkItem(at: folder.appending(path: "a"), to: folder.appending(path: name))
        }
        let data = try SystemCommand.run("/usr/bin/cpio", ["-o", "-H", "newc"], in: folder, input: "a\nb\nc\n")
        let done = try await rig.extract(try rig.file("s.cpio", data), .cpio)
        #expect(try files(done.output.url) == ["a": Self.body, "b": Self.body, "c": Self.body])
        #expect(done.output.skipped == SkippedItems())
    }

    /// A file whose contents never came is made last of the files, and still before the link that leads to it.
    @Test func aLinkToAFileThatComesLateStays() async throws {
        let folder = rig.url("in")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data().write(to: folder.appending(path: "a"))
        try FileManager.default.linkItem(at: folder.appending(path: "a"), to: rig.url("not-in-it"))
        try FileManager.default.createSymbolicLink(atPath: folder.path + "/l", withDestinationPath: "a")
        let data = try SystemCommand.run("/usr/bin/cpio", ["-o", "-H", "newc"], in: folder, input: "l\na\n")
        let done = try await rig.extract(try rig.file("s.cpio", data), .cpio)
        #expect(try DiskItem.all(in: done.output.url).map(\.link) == [nil, "a"])
        #expect(done.output.skipped == SkippedItems([.empty: 1]))
    }

    /// Nobody can say what was in them when the name that has the contents is not there.
    @Test func namesWithoutTheOneThatHasTheContentsAreCounted() async throws {
        let source = try rig.file("s.cpio", CpioWriter.archive(Array(Self.shared.dropLast())))
        let done = try await rig.extract(source, .cpio)
        #expect(try files(done.output.url) == ["a": Data(), "other": Data("x".utf8), "d/b": Data()])
        #expect(done.output.skipped == SkippedItems([.empty: 2]))
    }

    /// A conversion writes its entries in one pass, and could not fill the earlier names.
    @Test func noKindThatDoesThisIsConverted() {
        #expect(Set(ConversionPair.archives.map(\.source)) == [.zip, .tar, .gz, .rar])
    }

    @Test func anEmptyFileWithTwoNamesIsJustEmpty() async throws {
        let source = try rig.file(
            "s.cpio", CpioWriter.archive([.init("a", inode: 7, links: 2), .init("b", inode: 7, links: 2)]))
        let done = try await rig.extract(source, .cpio)
        #expect(try files(done.output.url) == ["a": Data(), "b": Data()])
        #expect(done.output.skipped == SkippedItems())
    }
}
