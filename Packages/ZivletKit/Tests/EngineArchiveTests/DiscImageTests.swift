import ArchiveTestSupport
import Foundation
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

/// A disc image may hold more than the one list of files that libarchive reads: the same files twice, or only a note in
/// the one and everything in the other. The images come from `hdiutil makehybrid`.
@Suite struct DiscImageTests {
    private static let told = SkippedItems([.otherFileList: 1])
    private static let sector = 2_048

    private let rig: ArchiveRig
    private let tree: URL

    init() throws {
        rig = try ArchiveRig()
        tree = rig.url("tree")
        try FileManager.default.createDirectory(
            at: tree.appending(path: "sub"), withIntermediateDirectories: true)
        for (name, data) in [
            ("README.TXT", Data("one".utf8)), ("SETUP.BIN", .noise(50_000)), ("sub/B.TXT", Data("b".utf8)),
        ] {
            try data.write(to: tree.appending(path: name))
        }
    }

    /// `hidden` are left out of the list that libarchive reads.
    private func image(_ kinds: [String], hiding hidden: [String] = []) throws -> URL {
        let url = rig.url("s.iso")
        let paths = hidden.map { tree.appending(path: $0).path }.joined(separator: ",")
        try SystemCommand.run(
            "/usr/bin/hdiutil",
            ["makehybrid", "-quiet", "-iso"] + kinds + (hidden.isEmpty ? [] : ["-hide-iso", "{\(paths)}"])
                + ["-o", url.path, tree.path],
            in: rig.dir.url)
        return url
    }

    private func extract(_ source: URL) async throws -> (files: [String], skipped: SkippedItems?) {
        let output = try await rig.extract(source, .iso).output
        return (try DiskItem.all(in: output.url).map(\.path), output.skipped)
    }

    @Test(arguments: [[], ["-joliet"], ["-udf"], ["-hfs"], ["-udf", "-hfs"]])
    func aDiscWithTheSameFilesTwiceHasNothingMissing(kinds: [String]) async throws {
        let found = try await extract(try image(kinds))
        #expect(found.files.count == 4 && found.skipped == SkippedItems(), "\(found)")
    }

    /// As on a disc that installs Windows: only a README that says to use another system.
    @Test(arguments: ["-udf", "-hfs"]) func aDiscWithMoreInTheOtherListSaysSo(kind: String) async throws {
        let found = try await extract(try image([kind], hiding: ["SETUP.BIN", "sub"]))
        #expect(found.files == ["README.TXT"] && found.skipped == Self.told, "\(found)")
    }

    /// The count is gone, or nobody filled it in.
    @Test func aListThatCannotBeCountedIsToldOf() async throws {
        let source = try image(["-udf"])
        var bytes = try Data(contentsOf: source)
        bytes[256 * Self.sector] = 0
        try bytes.write(to: source)
        #expect(try await extract(source).skipped == Self.told)
    }

    @Test func aDiscWithoutTheListZivletReadsIsRefused() async throws {
        let url = rig.url("u.iso")
        try SystemCommand.run(
            "/usr/bin/hdiutil", ["makehybrid", "-quiet", "-udf", "-o", url.path, tree.path], in: rig.dir.url)
        await #expect(throws: JobError.unsupportedInput(.unknownFormat)) { try await rig.extract(url, .iso) }
    }

    /// Two entries that lead to the same place on the disc are two names of one file.
    @Test func twoNamesOfOneFileBothHaveIt() async throws {
        let source = try image([])
        var bytes = try Data(contentsOf: source)
        func record(_ name: String) throws -> Int {
            try #require(bytes.range(of: Data(name.utf8))).lowerBound - 33
        }
        // Where the file is, and how long it is.
        let place = try record("SETUP.BIN") + 2
        let found = bytes[place..<place + 16]
        let other = try record("README.TXT") + 2
        bytes.replaceSubrange(other..<other + 16, with: found)
        try bytes.write(to: source)
        let output = try await rig.extract(source, .iso).output
        let items = try DiskItem.all(in: output.url).filter { $0.data == Data.noise(50_000) }
        #expect(items.map(\.path) == ["README.TXT", "SETUP.BIN"] && output.skipped == SkippedItems())
    }

    /// libarchive takes only a disc that is a set of its own.
    @Test func aDiscOfASetIsRefused() async throws {
        let source = try image([])
        var bytes = try Data(contentsOf: source)
        bytes[16 * Self.sector + 120] = 2
        try bytes.write(to: source)
        await #expect(throws: JobError.unsupportedInput(.unknownFormat)) { try await rig.extract(source, .iso) }
    }

    /// A disc that was written in several goes has a list for each, and the last one counts.
    @Test func aLaterSessionIsToldOf() async throws {
        let first = try Data(contentsOf: try image([]))
        let source = try rig.file("two.iso", first + Data(count: 150 * Self.sector) + first)
        #expect(try await extract(source).skipped == SkippedItems([.trailingData: 1]))
    }
}
