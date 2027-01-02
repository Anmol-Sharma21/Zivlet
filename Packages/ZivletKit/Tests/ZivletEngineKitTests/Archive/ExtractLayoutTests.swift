import Testing
import ZivletCore

@testable import ZivletEngineKit

@Suite("What an extraction publishes")
struct ExtractLayoutTests {
    private func layout(_ paths: String..., smart: Bool = true) throws -> ExtractLayout {
        let written = paths.map { path in
            let isFolder = path.hasSuffix("/")
            return ArchiveDestination(
                relativePath: isFolder ? String(path.dropLast()) : path, isFolder: isFolder, permissions: 0o755)
        }
        return try ExtractLayout.decide(written: written, isSmart: smart)
    }

    @Test func oneTopFolderIsPublishedUnderItsOwnName() throws {
        #expect(try layout("D/", "D/a", "D/b/c") == .item("D"))
        #expect(try layout("D/a", "D/b") == .item("D"), "a folder no entry names")
        #expect(try layout("D/") == .item("D"), "an empty folder")
    }

    @Test func macClutterDoesNotCount() throws {
        #expect(try layout(".DS_Store", "D/a", "D/.DS_Store") == .item("D"))
    }

    @Test func oneTopFileIsPublishedAlone() throws {
        #expect(try layout("log.txt") == .item("log.txt"))
        #expect(try layout("log.txt", ".DS_Store") == .item("log.txt"))
    }

    @Test func severalTopItemsStayInTheirFolder() throws {
        #expect(try layout("a", "b") == .wholeFolder)
        #expect(try layout("D/a", "b") == .wholeFolder)
    }

    /// A folder that holds only Finder's file is there on disk, so it counts.
    @Test func finderFilesAreLeftOutOfTheCountAtTheTopOnly() throws {
        #expect(try layout("y.txt", "x/.DS_Store") == .wholeFolder)
        #expect(try layout("x/.DS_Store") == .item("x"))
    }

    @Test func smartFolderOffAlwaysKeepsTheFolder() throws {
        #expect(try layout("D/a", smart: false) == .wholeFolder)
        #expect(try layout("log", smart: false) == .wholeFolder)
    }

    /// Published alone, `.zshenv` or `.ssh` beside an archive in the home folder would be obeyed, and never seen.
    @Test func aHiddenItemIsNeverPublishedAlone() throws {
        #expect(try layout(".zshenv") == .wholeFolder)
        #expect(try layout(".ssh/authorized_keys") == .wholeFolder)
    }

    /// HFS+ leaves these out of a name it looks up, so "\u{200C}.zshenv" is `.zshenv` there.
    @Test func aHiddenItemBehindAnInvisibleCharacterIsHidden() throws {
        let ignored =
            Array(0x200C...0x200F) + Array(0x202A...0x202E) + Array(0x206A...0x206F) + [0xFEFF, 0xAD, 0x2060, 0xE0001]
        for value in ignored {
            let mark = String(try #require(Unicode.Scalar(UInt32(value))))
            #expect(try layout(mark + ".zshenv") == .wholeFolder, "U+\(String(value, radix: 16))")
            #expect(try layout(mark + mark + ".ssh/config") == .wholeFolder, "U+\(String(value, radix: 16))")
        }
        #expect(try layout("\u{200C}") == .wholeFolder, "a name of nothing visible")
        #expect(try layout("a\u{200C}.b") == .item("a\u{200C}.b"))
    }

    /// "/" and a combining mark are one Swift `Character`; the disk still sees a folder and a file.
    @Test func aNameThatStartsWithACombiningMarkIsStillInsideItsFolder() throws {
        #expect(try layout("D/\u{301}x", "D/y") == .item("D"))
        #expect(try layout(".\u{301}x") == .wholeFolder)
    }

    @Test(arguments: [true, false])
    func anArchiveWithNothingInItIsDamaged(smart: Bool) {
        #expect(throws: JobError.unsupportedInput(.archiveDamaged)) { try layout(smart: smart) }
        // Finder's file says that the archive was read, so it is not damaged.
        #expect(throws: JobError.nothingToExtract(SkippedItems([.companion: 1]))) {
            try layout(".DS_Store", smart: smart)
        }
    }
}
