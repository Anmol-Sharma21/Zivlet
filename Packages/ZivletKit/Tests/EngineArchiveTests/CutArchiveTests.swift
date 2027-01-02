import ArchiveTestSupport
import Foundation
import Testing
import ZivletCore
import ZivletEngineKit

@testable import EngineArchive

/// An archive that was cut off, wherever that happened, is refused, or the user hears that it may be incomplete. It is
/// never taken for a whole one with fewer files.
@Suite struct CutArchiveTests {
    enum Kind: CaseIterable, CustomTestStringConvertible {
        case zip, tar, tarGzip, sevenZip, cpio, iso, cab, lha, rar4, rar5

        var testDescription: String { "\(self)" }

        var format: FormatID {
            switch self {
            case .zip: .zip
            case .tar: .tar
            case .tarGzip: .gz
            case .sevenZip: .sevenZ
            case .cpio: .cpio
            case .iso: .iso
            case .cab: .cab
            case .lha: .lha
            case .rar4, .rar5: .rar
            }
        }

        /// Small steps, except in a disc image, which is made of blocks of 2 KB and has hundreds of KB of them.
        var step: Int { self == .iso ? 2_048 : 1 }
    }

    private static let refusals: [JobError] = [.unsupportedInput(.archiveDamaged), .unsupportedInput(.unknownFormat)]
    private static let files = [
        ("a", Data.noise(700)), ("b", Data.noise(900, seed: 7)), ("c", Data.noise(40, seed: 9)),
    ]
    .map { (name: $0.0, data: $0.1) }

    private let rig: ArchiveRig

    init() throws { rig = try ArchiveRig() }

    private func whole(_ kind: Kind) throws -> Data {
        func written(_ writer: ArchiveWriter.Format) throws -> Data {
            try Data(contentsOf: rig.archive("whole", writer, Self.files.map { .file($0.name, $0.data) }))
        }
        return switch kind {
        case .zip: try written(.zip)
        case .tar: try written(.tar())
        case .tarGzip: try written(.tar(filter: "gzip"))
        case .sevenZip: try written(.sevenZip)
        case .cpio: try written(.cpio)
        case .iso: try written(.iso9660)
        case .cab: CABWriter.archive(Self.files)
        case .lha: LHAWriter.archive(Self.files)
        case .rar4: RAR4Writer.archive(Self.files)
        case .rar5: RAR5Writer.archive(Self.files.map { .init($0.name, $0.data) })
        }
    }

    /// Every entry's data, and whether the end was missing.
    private func read(_ url: URL, _ format: FormatID) throws(JobError) -> (data: [Data], lacksEnd: Bool) {
        try LibArchiveSession.run { () throws(JobError) in
            let source = try ArchiveSource(url, format, flag: CancellationFlag())
            let reader = try source.open(flag: CancellationFlag())
            var found: [Data] = []
            while let header = try reader.next() {
                guard header.entry.kind == .file else { continue }
                var data = Data()
                while let block = try reader.read() { data.append(contentsOf: block.bytes) }
                found.append(data)
            }
            return (found, reader.endFlaw == .missingEnd)
        }
    }

    @Test(arguments: Kind.allCases) func noCutPassesForAWholeArchive(kind: Kind) throws {
        let whole = try whole(kind)
        let all = try read(try rig.file("fine", whole), kind.format)
        #expect(all.data.count == Self.files.count && !all.lacksEnd)
        var silent: [Int] = []
        for length in stride(from: 1, to: whole.count, by: kind.step) {
            let cut = try rig.file("cut", whole.prefix(length))
            do throws(JobError) {
                let found = try read(cut, kind.format)
                // Without its last bytes an archive can still hold everything.
                if !found.lacksEnd, found.data != all.data { silent.append(length) }
            } catch {
                #expect(Self.refusals.contains(error), "\(length): \(error)")
            }
        }
        #expect(silent.isEmpty, "\(silent.count) of \(whole.count): \(silent.prefix(12))")
    }

    /// The same through the engine, at the places where a file has just ended and where it has not.
    @Test(arguments: [Kind.zip, .tar, .tarGzip, .rar4, .rar5]) func everyCutIsRefusedOrNoted(kind: Kind) async throws {
        let whole = try whole(kind)
        let target = kind.format == .tar ? FormatID.zip : .tar
        for length in [1, 100, 600] + Array(stride(from: 512, to: whole.count - 2_048, by: 512)) {
            let source = try rig.file("cut", whole.prefix(length))
            do {
                let done = try await rig.convert(source, kind.format, to: target)
                #expect(done.output.skipped == SkippedItems([.missingEnd: 1]), "\(length)")
            } catch let error as JobError {
                #expect(Self.refusals.contains(error), "\(length): \(error)")
            }
        }
    }

    /// Old tools end an archive without the mark, and nothing is missing there: it is published, with the note.
    @Test func anArchiveMadeWithoutAnEndIsPublishedWithANote() async throws {
        let tar = try whole(.tar)
        let end = try #require(tar.range(of: Data(count: 1_024), options: .backwards)).lowerBound
        let lastFile = (0..<end).last { tar[$0] != 0 }.map { ($0 / 512 + 1) * 512 } ?? 0
        let sources = [
            (try rig.file("old.rar", RAR4Writer.archive(Self.files, hasEnd: false)), FormatID.rar),
            (try rig.file("old.tar", tar.prefix(lastFile)), .tar),
            (try rig.file("old.tar.gz", GzipBytes.member(tar.prefix(lastFile))), .gz),
        ]
        for (source, format) in sources {
            let done = try await rig.convert(source, format, to: .zip)
            #expect(try readAll(done.output.url, as: .zip).map(\.data) == Self.files.map(\.data), "\(format)")
            #expect(done.output.skipped == SkippedItems([.missingEnd: 1]), "\(format)")
        }
    }
}
