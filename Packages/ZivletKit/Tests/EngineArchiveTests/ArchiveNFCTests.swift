import ArchiveTestSupport
import Foundation
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import EngineArchive

/// Names in the bytes of what Zivlet writes, not as a library gives them back: a reader on a Mac would
/// normalise them and hide the mistake.
@Suite struct ArchiveNFCTests {
    private static let names = ["caf\u{E9}.txt", "dir/\u{FC}n\u{EF}code name.txt"]
    /// A letter and the accent after it, for each accent in the names and in the link's target.
    private static let decomposed = ["e\u{301}", "u\u{308}", "i\u{308}", "o\u{308}"].map { Data($0.utf8) }
    private static let link = "l\u{F6}nk"

    private let rig: ArchiveRig

    init() throws { rig = try ArchiveRig() }

    static func spelled(_ name: String, decomposed: Bool) -> String {
        decomposed ? name.decomposedStringWithCanonicalMapping : name
    }

    private func source(_ format: FormatID, decomposed: Bool) throws -> URL {
        let names = Self.names.map { Self.spelled($0, decomposed: decomposed) }
        let link = Self.spelled(Self.link, decomposed: decomposed)
        if format == .rar {
            return try rig.file(
                "s.rar",
                RAR5Writer.archive(
                    names.map { .init($0, Data("x".utf8)) } + [.init(link, link: .symlink(names[0]))]))
        }
        let writer: ArchiveWriter.Format = format == .zip ? .zip : .tar(filter: format == .gz ? "gzip" : nil)
        return try rig.archive(
            "s.\(format.rawValue)", writer, names.map { .file($0) } + [.symlink(link, to: names[0])])
    }

    /// The file's bytes, unpacked when it is a tar.gz.
    private func bytes(_ url: URL, _ format: FormatID) throws -> Data {
        guard format == .gz, let raw = ArchiveReaderSet.sets(for: .gz).last else { return try Data(contentsOf: url) }
        return try read(url, raw).reduce(Data()) { $0 + $1.data }
    }

    @Test(arguments: Array(ConversionPair.archives), [true, false])
    func namesAreComposedInTheFileItself(pair: ConversionPair, decomposed: Bool) async throws {
        let source = try source(pair.source, decomposed: decomposed)
        if decomposed, pair.source != .gz {
            let given = try Data(contentsOf: source)
            #expect(Self.decomposed.contains { given.range(of: $0) != nil }, "the sample itself is decomposed")
        }
        let output = try await rig.convert(source, pair.source, to: pair.target).output.url
        let written = try bytes(output, pair.target)
        for name in Self.names + [Self.link] { #expect(written.range(of: Data(name.utf8)) != nil, "\(name)") }
        for sequence in Self.decomposed { #expect(written.range(of: sequence) == nil) }
        guard pair.target == .zip else { return }
        let entries = try ZipDirectory(output).entries
        #expect(entries.count == 3 && entries.allSatisfy(\.isUTF8))
    }

    /// The one entry of a compressed file is named after the file, whose name the disk may hold decomposed.
    @Test(arguments: [FormatID.zip, .tar]) func aNameTakenFromTheDiskIsComposed(target: FormatID) async throws {
        let source = try rig.archive("cafe\u{301}.gz", .raw(filter: "gzip"), [.file("x")])
        let written = try Data(contentsOf: try await rig.convert(source, .gz, to: target).output.url)
        #expect(written.range(of: Data("caf\u{E9}".utf8)) != nil)
        #expect(written.range(of: Self.decomposed[0]) == nil)
    }
}
