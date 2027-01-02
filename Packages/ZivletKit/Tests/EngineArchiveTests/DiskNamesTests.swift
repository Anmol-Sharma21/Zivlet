import ArchiveTestSupport
import Darwin
import Foundation
import TestSupport
import Testing
import ZivletCore

@testable import EngineArchive
@testable import ZivletEngineKit

/// What disks take for one name, against what Zivlet does. Each run tries some hundred names in the temporary
/// folder; `ZIVLET_NAME_SWEEP=<folder>` tries every letter of Unicode on that folder's disk, with `ZIVLET_NAME_SWEEP_KIND`
/// "small" for a FAT, which gets slow with its folders' sizes, and `ZIVLET_NAME_SWEEP_RANGE` "f000-f8ff" only those
/// letters. `Scripts/name-sweep.sh` does so on images of five kinds.
@Suite struct DiskNamesTests {
    private static let sweep = ProcessInfo.processInfo.environment["ZIVLET_NAME_SWEEP"]
    private static let isSmall = ProcessInfo.processInfo.environment["ZIVLET_NAME_SWEEP_KIND"] == "small"

    private static let onlyRange: ClosedRange<UInt32>? = {
        let ends = (ProcessInfo.processInfo.environment["ZIVLET_NAME_SWEEP_RANGE"] ?? "").split(separator: "-")
            .compactMap { UInt32($0, radix: 16) }
        return ends.count == 2 && ends[0] <= ends[1] ? ends[0]...ends[1] : nil
    }()
    /// A Mac's own use of the private letters, with what FAT and exFAT take for ASCII.
    private static let macPrivate: ClosedRange<UInt32> = 0xF000...0xF8FF

    private let rig: ArchiveRig
    private let folder: URL

    init() throws {
        rig = try ArchiveRig()
        folder = Self.sweep.map { URL(filePath: $0) } ?? rig.dir.url
    }

    /// No disk has one file for two names with different keys: so no two items of an archive are one on any disk.
    @Test func namesThatAreOneOnTheDiskHaveOneKey() throws {
        let place = try scratch("names")
        let directory = open(place.path, O_RDONLY | O_DIRECTORY)
        defer { close(directory) }
        var made: [ino_t: String] = [:]
        var wrong: [String] = []
        var twins = 0
        for name in Self.groups().joined() {
            let file = openat(directory, name, O_CREAT | O_EXCL | O_WRONLY, 0o600)
            var info = stat()
            if file >= 0 {
                // An empty file on FAT has no number of its own.
                if Self.isSmall, Darwin.write(file, "x", 1) == 1 { _ = fsync(file) }
                #expect(fstat(file, &info) == 0)
                made[info.st_ino] = name
                close(file)
            } else if errno == EEXIST, fstatat(directory, name, &info, 0) == 0, let first = made[info.st_ino] {
                twins += 1
                if ArchiveNames.key(first) != ArchiveNames.key(name) {
                    wrong.append("\(Self.hex(first)) | \(Self.hex(name))")
                }
            }
        }
        print("names: \(made.count) files, \(twins) twins, \(wrong.count) without one key")
        for pair in wrong.prefix(40) { print("names: one on the disk: \(pair)") }
        #expect(wrong.isEmpty)
    }

    /// Every way to give a target, a link and a folder three names of one letter. No link that stays may end outside the
    /// item, by what the system itself says, and none may end nowhere.
    @Test func noLinkLeavesItsItemByAName() throws {
        var (kept, left) = (0, 0)
        var batch: [(target: String, link: String, folder: String)] = []
        for (number, group) in Self.groups().filter(Self.canBeListed).enumerated()
        where number.isMultiple(of: Self.linkStep) {
            for target in group {
                for link in group where link != target {
                    for folder in group.filter({ $0 != link }).prefix(3) { batch.append((target, link, folder)) }
                }
            }
            guard batch.count >= Self.batch else { continue }
            let found = try extract(batch)
            (kept, left) = (kept + found.kept, left + found.left)
            batch = []
        }
        let found = try extract(batch)
        print("links: \(kept + found.kept) kept, \(left + found.left) left out")
        #expect(kept + found.kept > 0 && left + found.left > 0)
    }

    // MARK: Names

    /// Making links on a FAT takes hours for all: there every tenth group has them, and all have their names tried.
    private static let linkStep = isSmall && onlyRange == nil ? 10 : 1
    /// A FAT takes ever longer for each item more in a folder.
    private static let batch = isSmall ? 1_500 : 20_000
    private static let bases = ["a", "\u{3B1}", "\u{3C9}", "i", "\u{130}", "s", "\u{17F}", "\u{1100}", "\u{F40}"]
    private static let marks = [
        "\u{301}", "\u{307}", "\u{323}", "\u{345}", "\u{342}", "\u{313}", "\u{338}", "\u{34F}", "\u{5B0}", "\u{F71}",
        "\u{F72}",
        "\u{F73}", "\u{F81}", "\u{200C}", "\u{1161}", "\u{11A8}",
    ]
    private static let fewBases = ["a", "\u{3B1}", "\u{1100}"]
    private static let fewMarks = ["\u{307}", "\u{345}", "\u{F81}", "\u{200C}", "\u{1161}"]
    private static let few: [ClosedRange<UInt32>] = [
        0xC0...0xFF, 0x130...0x131, 0x1C4...0x1CC, 0x390...0x3B0, 0x10A0...0x10A5, 0x1C90...0x1C92, 0x1E9E...0x1E9F,
        0x1F80...0x1F8F, 0x200B...0x200D, 0xF001...0xF02A, 0xFB00...0xFB06, 0xFF21...0xFF23,
    ]

    private static func groups() -> [[String]] {
        let ranges = sweep == nil ? few : [onlyRange ?? 0x20...0x10FFFF]
        let letters = ranges.lazy.joined().compactMap(Unicode.Scalar.init).filter(isTried).map {
            forms("q" + String($0))
        }
        if onlyRange != nil { return Array(letters) }
        let ends = sweep == nil ? ["", "\u{345}"] : marks + [""]
        let (bases, marks) = sweep == nil ? (fewBases, fewMarks) : (bases, marks)
        let marked = bases.flatMap { base in
            marks.flatMap { one in
                ends.map { two in forms("z" + base + one + two) + [String("z" + base + two + one)] }
            }
        }
        return letters + marked.map(distinct)
    }

    /// Of a Korean consonant, an accent and a vowel, FAT32 lists the last two swapped and then finds no file by that name:
    /// an extraction that has one fails as a whole.
    private static func canBeListed(_ group: [String]) -> Bool {
        !isSmall || !group.contains { $0.unicodeScalars.contains("\u{1100}") }
    }

    private static func isTried(_ scalar: Unicode.Scalar) -> Bool {
        if macPrivate.contains(scalar.value) { return true }
        let about = scalar.properties
        switch about.generalCategory {
        case .unassigned, .privateUse, .control, .surrogate: return false
        default: break
        }
        guard scalar != "/", isSmall else { return scalar != "/" }
        return scalar.value < 0x3000 || (0xF900...0xFFFF).contains(scalar.value) && about.isAlphabetic
    }

    /// A name in every case and composition, and with a character that cannot be seen.
    private static func forms(_ name: String) -> [String] {
        distinct([
            name, name.uppercased(), name.lowercased(), name.decomposedStringWithCanonicalMapping,
            name.precomposedStringWithCanonicalMapping, name.decomposedStringWithCompatibilityMapping,
            name.folding(options: [.caseInsensitive], locale: nil), name.lowercased().uppercased().lowercased(),
            georgian(name), standIns(name), name.decomposedStringWithCanonicalMapping.uppercased().lowercased(),
        ])
    }

    /// What FAT and exFAT take U+F001–F02A for.
    private static func standIns(_ name: String) -> String {
        let marks = Array("\"*:<>?\\| .\u{F000}".unicodeScalars)
        return String(
            String.UnicodeScalarView(
                name.unicodeScalars.map { scalar in
                    switch scalar.value {
                    case 0xF001...0xF01F: Unicode.Scalar(scalar.value - 0xF000) ?? scalar
                    case 0xF020...0xF02A: marks[Int(scalar.value - 0xF020)]
                    default: scalar
                    }
                }))
    }

    /// The other small letter of an old Georgian capital.
    private static func georgian(_ name: String) -> String {
        String(
            String.UnicodeScalarView(
                name.unicodeScalars.map {
                    (0x10A0...0x10C5).contains($0.value) ? Unicode.Scalar($0.value + 0x30) ?? $0 : $0
                }))
    }

    /// By their bytes: `String` takes two compositions for one.
    private static func distinct(_ names: [String]) -> [String] {
        var seen: Set<[UInt8]> = []
        return names.filter { !$0.utf8.contains(UInt8(ascii: "/")) && seen.insert(Array($0.utf8)).inserted }
    }

    private static func hex(_ name: String) -> String {
        name.unicodeScalars.map { String($0.value, radix: 16) }.joined(separator: " ")
    }

    // MARK: Trees

    private func scratch(_ name: String) throws -> URL {
        let place = folder.appending(path: "\(name)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try #require(mkdir(place.path, 0o700) == 0)
        return place
    }

    /// Through the folder, the target leads to the marker; through the link, out of the item.
    private func extract(_ batch: [(target: String, link: String, folder: String)]) throws -> (kept: Int, left: Int) {
        var entries: [TestEntry] = [
            .file("App/marker"), .file("App/none", Data()), .symlink("App/empty", to: "none"),
        ]
        for (number, names) in batch.enumerated() {
            let around = "App/c\(number)/"
            entries += [
                .folder(around + names.folder), .symlink(around + names.link, to: ".."),
                .symlink("App/x\(number)", to: "c\(number)/\(names.target)/../../marker"),
            ]
        }
        let source = try rig.archive("s.tar", .tar(), entries)
        let place = try scratch("links")
        defer { try? FileManager.default.removeItem(at: place) }
        let flag = CancellationFlag()
        let result = try ArchiveExtractor(
            ArchiveSource(source, .tar, flag: flag), password: nil,
            into: .init(folder: place, published: place, freeBytes: .max), flag: flag, progress: .discard
        ).run()
        let contents = try StagedTree.check(place, publishing: "App")
        #expect(contents.items.allSatisfy { $0.path == "App" || $0.path.utf8.starts(with: "App/".utf8) })
        #expect(contents.items.contains { $0.path == "App/empty" }, "An ordinary link stays on every disk.")
        return (try links(in: place), result.skipped[.link])
    }

    /// The kernel follows each link that is there.
    private func links(in place: URL) throws -> Int {
        let item = try #require(Self.real(place.appending(path: "App").path)) + "/"
        var (count, wrong) = (0, [String]())
        try StagedTree.visit(place) { path, _, info in
            guard info.st_mode & S_IFMT == S_IFLNK else { return }
            count += 1
            let end = Self.real(place.path + "/" + path).map { $0 + "/" }
            if end?.utf8.starts(with: item.utf8) != true { wrong.append("\(Self.hex(path)): \(end ?? "nowhere")") }
        }
        #expect(wrong.isEmpty, "\(wrong.prefix(20))")
        return count
    }

    private static func real(_ path: String) -> String? {
        let file = open(path, O_RDONLY | O_CLOEXEC)
        guard file >= 0 else { return nil }
        defer { close(file) }
        var bytes = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard fcntl(file, F_GETPATH, &bytes) == 0 else { return nil }
        return String(decoding: bytes.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    }
}
