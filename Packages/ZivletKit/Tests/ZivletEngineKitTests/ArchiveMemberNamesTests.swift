import Foundation
import Testing

@testable import ZivletEngineKit

@Suite("Names in an archive made from files")
struct ArchiveMemberNamesTests {
    private static let uuid = "0E6F3A52-5B0B-4C0E-9B8E-6B0E0D1F2A3C"

    @Test(arguments: [
        ("report.csv", "report.csv"), ("a\\b.txt", "a-b.txt"), ("line\nbreak", "line-break"), ("C:notes", "C:notes"),
        ("C:", "C-"),
        ("x\u{F022}", "x\u{F022}"), ("\u{F029}a", "\u{F029}a"), ("\u{F029}", "-"), (".\u{F029}", ".-"),
        ("\u{F029}\u{F029}", "--"), ("a\u{F000}\u{F02A}", "a--"), ("\u{F029}.namedfork", "-.namedfork"),
        ("10:30", "10:30"), ("हिंदी.txt", "हिंदी.txt"),
    ])
    func aNameIsOneSafePart(name: String, expected: String) throws {
        let made = ArchiveMemberNames.entryName(name)
        #expect(made == expected)
        #expect(try ArchiveNames.components(Array(made.utf8)) == [ArchiveNames.nfc(expected)])
    }

    /// Dropped from two places, they would be poured into one folder.
    @Test func foldersOfOneNameStayApart() {
        let tops = ArchiveMemberNames.tops([
            ("Photos", true), ("photos", true), ("Photos 2", true), ("a.txt", false), ("a.txt", false),
        ])
        #expect(tops == ["Photos", "photos 2", "Photos 2 2", "a.txt", "a.txt"])
    }

    @Test(arguments: [
        (".DS_Store", true), ("._a.txt", false), ("__MACOSX", false), (".zivlet-1234", false),
        (".zivlet-notes.txt", false),
        (".zivlet-\(Self.uuid)", true), (".zivlet-\(Self.uuid).out", true), (".zivlet-move-\(Self.uuid)", true),
        (".zivlet-\(Self.uuid).txt", false), (".zivlet-\(Self.uuid)x", false), ("._", false),
        (".hidden", false), ("_a", false),
    ])
    func onlyFindersAndZivletsOwnFilesAreLeftOutSilently(name: String, leftOut: Bool) {
        #expect(ArchiveMemberNames.isLeftOut(name) == leftOut)
    }
}
