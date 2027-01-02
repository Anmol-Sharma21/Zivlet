import Foundation
import Testing
import ZivletCore

@testable import ZivletEngineKit

@Suite("What happens to one archive entry")
struct ArchiveEntryPolicyTests {
    @Test(arguments: [
        "../x", "a/../../x", "a/../x", "..", "a/..", "/etc/hosts", "//server/x", "C:/x", "c:\\x", "./C:/x", "C:\\",
        "a\\..\\x", "..\\x", "\\etc\\x", "\\\\server\\share\\x", "a/..\\..\\x", "./../x", "a//../x",
        "x/..namedfork/rsrc", "x/..NamedFork/data",
    ])
    func anEntryThatLeavesTheFolderIsLeftOut(_ path: String) throws {
        #expect(try decisions(for: [.file(path)]) == [.skip(.outside)])
        #expect(try decisions(for: [.folder(path)]) == [.skip(.outside)])
    }

    /// A colon is an ordinary character in a Mac's file names; only before a separator does it follow a drive's letter.
    @Test(arguments: ["a:b", "C:notes.txt", "./C:x", "C:", "x/C:/y", "10:30"])
    func aColonAloneIsNoDrive(_ path: String) throws {
        let name = path.hasPrefix("./") ? String(path.dropFirst(2)) : path
        #expect(try decisions(for: [.file(path)]).map(\.path) == [name])
    }

    /// A combining mark joins the separator before it into one Swift `Character`; the disk sees two names.
    @Test(arguments: [
        ("/\u{301}etc/x", ArchiveSkipReason.outside), ("a/\u{301}x/../../y", .outside), ("a/../\u{301}x", .outside),
        ("\\\u{301}x", .outside), ("a/\u{FE0F}/../../y", .outside),
    ])
    func aCombiningMarkDoesNotHideASeparator(path: String, reason: ArchiveSkipReason) throws {
        #expect(try decisions(for: [.file(path)]) == [.skip(reason)])
    }

    @Test func anOverlongEncodingOfDotsAndSlashesIsNotDecodedAsThem() throws {
        // C0 AE C0 AE C0 AF is "../" for a careless UTF-8 decoder; here it is not UTF-8, so it is DOS text.
        let entry = ArchiveEntry(path: [0xC0, 0xAE, 0xC0, 0xAE, 0xC0, 0xAF, 0x78], kind: .file, size: 1)
        #expect(try decisions(for: [entry]).map(\.path) == ["└«└«└»x"])
    }

    @Test(arguments: ["a\0b", "a\nb", "a\r\nb", "tab\tx", "\u{7F}", "c1\u{85}", "ok/\u{1B}[31m", "a\0/../x"])
    func controlCharactersAreRefused(_ path: String) throws {
        #expect(try decisions(for: [.file(path)]) == [.skip(.badName)])
    }

    @Test func longNamesAndPathsAreRefusedNotCut() throws {
        let fits = String(repeating: "n", count: 255)
        #expect(try paths(.file(fits)) == [fits])
        #expect(try decisions(for: [.file(fits + "n")]) == [.skip(.tooLong)])
        #expect(try decisions(for: [.file("é" + String(repeating: "n", count: 254))]) == [.skip(.tooLong)])
        #expect(try decisions(for: [.file("d/" + fits + "n/x")]) == [.skip(.tooLong)])
        let deep = String(repeating: "d/", count: 512) + "x"
        #expect(deep.utf8.count == 1_025)
        #expect(try decisions(for: [.file(deep)]) == [.skip(.tooLong)])
        #expect(try decisions(for: [.file(String(repeating: "d/", count: 1_000_000))]) == [.skip(.tooLong)])
    }

    /// PATH_MAX is 1,024 bytes with the closing NUL, and the folder's own path counts.
    @Test func thePathLimitIncludesTheFolder() throws {
        let room = 1_023 - URL.sampleRoot.path.utf8.count - 1
        let name = String(repeating: "d", count: 99) + "/"
        let path = String(String(repeating: name, count: 11).prefix(room - 2)) + "xx"
        #expect(path.utf8.count == room)
        #expect(try decisions(for: [.file(path)]).first?.skipReason == nil)
        #expect(try decisions(for: [.file("d" + path)]) == [.skip(.tooLong)])
    }

    @Test func aHardlinkToNoFileIsLeftOut() throws {
        let all = try decisions(for: [
            .hardlink("h1", to: "later.txt"), .hardlink("h2", to: "/etc/hosts"), .hardlink("h3", to: "../x"),
            .hardlink("h4", to: "h4"), ArchiveEntry(path: Array("h5".utf8), kind: .hardlink), .file("later.txt"),
        ])
        #expect(all.dropLast().allSatisfy { $0 == .skip(.link) })
        #expect(all.last?.path == "later.txt")
    }

    /// The published tree holds one link per file, so a hardlink to an entry already written becomes a copy of it.
    @Test func aHardlinkToAWrittenFileIsACopyOfIt() throws {
        let all = try decisions(for: [
            .file("D/a.txt", mode: 0o640), .hardlink("b.txt", to: "./D/a.txt"), .hardlink("c.txt", to: "b.txt"),
            .folder("E"), .hardlink("e", to: "E"), .hardlink("../f", to: "D/a.txt"),
        ])
        let first = ArchiveDestination(relativePath: "D/a.txt", isFolder: false, permissions: 0o640)
        guard case .copy(let source, let copy) = all[1] else { return #expect(Bool(false), "\(all[1])") }
        #expect(source == first && copy.relativePath == "b.txt")
        #expect(all[2].path == "c.txt")
        #expect(all[4] == .skip(.link) && all[5] == .skip(.outside))
    }

    /// A link waits until the end, so what follows "through" it lands in a real folder inside the root.
    @Test func writingThroughALinkStaysInside() throws {
        let all = try decisions(for: [
            .symlink("out", to: "/etc"), .file("out/passwd"), .symlink("OUT/x", to: "/"), .file("Out/x/y"),
        ])
        #expect(all.map(\.path) == [nil, "out/passwd", nil, "out/x/y"])
    }

    /// A hardlink to a renamed twin follows the entry it names, not the file that holds the name on disk.
    @Test func aHardlinkToATwinFollowsTheEntryItNames() throws {
        let all = try decisions(for: [.file("A.txt"), .file("a.txt"), .hardlink("l", to: "a.txt")])
        guard case .copy(let source, _) = all[2] else { return #expect(Bool(false), "\(all[2])") }
        #expect(source.relativePath == "a 2.txt")
    }

    /// A later entry of the same name takes it over, even when it is left out itself.
    @Test func aHardlinkNeverFallsBackToAnOlderTwin() throws {
        let long = String(repeating: "n", count: 255)
        let room = 1_023 - URL.sampleRoot.path.utf8.count - 1
        let folders = String(repeating: String(repeating: "d", count: 99) + "/", count: (room - 1) / 100)
        let full = folders + String(repeating: "f", count: room - folders.utf8.count)
        #expect(full.utf8.count == room)
        #expect(
            try decisions(for: [.file(full), .file(full), .hardlink("l", to: full)]).dropFirst()
                == [.skip(.tooLong), .skip(.link)])
        #expect(
            try decisions(for: [.file(full), .file("a"), .hardlink(full, to: "a"), .hardlink("l", to: full)])
                .dropFirst(2) == [.skip(.tooLong), .skip(.link)])
        #expect(try paths(.file("a"), .symlink("a", to: "/etc/hosts"), .hardlink("l", to: "a")) == ["a", nil, nil])
        #expect(try paths(.file(long), .hardlink("l", to: long)) == [long, "l"])
    }

    @Test(arguments: [
        ArchiveEntry.Kind.fifo, .characterDevice, .blockDevice, .socket, .unknown,
    ])
    func specialFilesAreNeverCreated(kind: ArchiveEntry.Kind) throws {
        #expect(try decisions(for: [ArchiveEntry(path: Array("n".utf8), kind: kind)]) == [.skip(.node)])
    }

    /// Whatever the archive says: its owner can use what was extracted, and nobody else can change it.
    @Test(arguments: [
        (UInt16(0o4755), UInt16(0o755), UInt16(0o755)), (0o2755, 0o755, 0o755), (0o1777, 0o755, 0o755),
        (0o7644, 0o644, 0o744), (0o100644, 0o644, 0o744), (0, 0o600, 0o700), (0o444, 0o644, 0o744),
        (0o022, 0o600, 0o700), (0o666, 0o644, 0o744), (0o577, 0o755, 0o755), (0o070, 0o650, 0o750),
        (.max, 0o755, 0o755),
    ])
    func permissionsAreSafeAndUsable(mode: UInt16, file: UInt16, folder: UInt16) throws {
        let all = try decisions(for: [.file("f", mode: mode), .folder("d", mode: mode), .hardlink("l", to: "f")])
        #expect(all.map(\.permissions) == [file, folder, file])
    }

    /// On a volume without extended attributes `._a` *is* `a`'s metadata, its quarantine included.
    @Test(arguments: [
        "._a", "D/._a", "__MACOSX/a", "__MACOSX/D/._a", "D\\._a", "._\u{301}a", "._d/a", "./__MACOSX/x", "D/./._a",
    ])
    func macClutterIsLeftOut(_ path: String) throws {
        #expect(try decisions(for: [.file(path), .folder(path)]) == [.skip(.clutter), .skip(.clutter)])
    }

    @Test func namesThatOnlyLookLikeClutterAreKept() throws {
        #expect(try paths(.file("._"), .file("D/__MACOSX/a"), .file("_.a")) == ["._", "D/__MACOSX/a", "_.a"])
        #expect(try paths(.folder("__MACOSX")) == [nil])
    }

    @Test func dotsEmptyPartsAndTheRootItself() throws {
        #expect(try paths(.file("./a//b/./c")) == ["a/b/c"])
        #expect(try decisions(for: [.folder("./"), .folder(".")]) == [.skip(.root), .skip(.root)])
        #expect(try paths(.file("...")) == ["..."])
        #expect(try paths(.file("a..b/..c")) == ["a..b/..c"])
    }

    /// A name libarchive can't read comes as none, and the file behind it is missed: only a folder "." is no loss.
    @Test func anEntryWithoutANameIsNotTheRoot() throws {
        let entries: [ArchiveEntry] = [.file(""), .folder(""), .file("."), .file("./.")]
        #expect(try decisions(for: entries) == Array(repeating: .skip(.badName), count: entries.count))
    }

    /// DOS-made ZIPs separate with "\" and mark a folder only by a closing separator.
    @Test func backslashesSeparateAndAClosingOneMakesAFolder() throws {
        let all = try decisions(for: [.file("dir\\sub\\", size: 0), .file("dir\\sub\\a.txt")])
        guard case .write(let folder) = all[0] else { return #expect(Bool(false), "left out") }
        #expect(folder.isFolder && folder.relativePath == "dir/sub")
        #expect(all[1].path == "dir/sub/a.txt")
    }

    @Test func bidiControlsBecomeDashes() throws {
        #expect(try paths(.file("invoice\u{202E}fdp.exe")) == ["invoice-fdp.exe"])
        #expect(try paths(.file("\u{2066}a\u{2069}/b\u{202A}")) == ["-a-/b-"])
        #expect(try paths(.file(".\u{202E}./x")) == [".-./x"])
    }
}

@Suite("Names that are one name on a Mac disk")
struct ArchiveTwinTests {
    @Test(arguments: [
        ("A.txt", "a.txt", "a 2.txt"), ("caf\u{E9}", "cafe\u{301}", "caf\u{E9} 2"), ("x", "x", "x 2"),
        ("stra\u{DF}e.txt", "STRASSE.txt", "STRASSE 2.txt"), ("\u{FB01}n", "fin", "fin 2"),
        ("\u{3C2}", "\u{3A3}", "\u{3A3} 2"), ("CAF\u{C9}.a", "cafe\u{301}.A", "caf\u{E9} 2.A"),
        (".hidden", ".Hidden", ".Hidden 2"), ("a\u{202E}", "a-", "a- 2"), ("a", "./A", "A 2"),
    ])
    func theSecondTwinGetsANumber(first: String, second: String, expected: String) throws {
        let all = try paths(.file(first), .file(second))
        #expect(all[1].map { Array($0.utf8) } == Array(expected.utf8))
    }

    @Test func aNumberThatIsTakenIsPassedOver() throws {
        #expect(
            try paths(.file("a.txt"), .file("A 2.txt"), .file("A.txt"), .file("a.TXT"), .file("a 2.txt"))
                == ["a.txt", "A 2.txt", "A 3.txt", "a 4.TXT", "a 2 2.txt"])
    }

    @Test func foldersThatDifferOnlyInCaseAreOneFolder() throws {
        #expect(
            try paths(.folder("Photos"), .file("photos/a"), .file("PHOTOS/A"), .folder("photos"))
                == ["Photos", "Photos/a", "Photos/A 2", "Photos"])
    }

    @Test func aFolderNamedLikeAFileGetsItsOwnName() throws {
        #expect(
            try paths(.file("a"), .file("A/b"), .folder("a"), .file("a/c"), .file("a 2"), .file("a 2/d"))
                == ["a", "A 2/b", "A 2", "A 2/c", "a 2 2", "a 2 3/d"])
        #expect(try paths(.file("d/x"), .file("D")) == ["d/x", "D 2"])
    }

    @Test func aNumberedNameStaysWithinTheLimit() throws {
        let stem = String(repeating: "é", count: 125)
        let all = try paths(.file(stem + ".jpeg"), .file(stem + ".JPEG"))
        let second = try #require(all[1])
        #expect(second.utf8.count <= 255 && second.hasSuffix(" 2.JPEG"))
    }

    /// Each twin must not look at every number again: 50,000 of them take a moment, not minutes.
    @Test(.timeLimit(.minutes(1))) func manyTwinsStayFast() throws {
        var policy = ArchiveEntryPolicy(root: .sampleRoot)
        for _ in 0..<49_999 { _ = try policy.decide(.file("a")) }
        #expect(try policy.decide(.file("A")).path == "A 50000")
    }
}
