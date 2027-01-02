import Foundation
import Testing

@testable import ZivletEngineKit

@Suite("Archive entry names")
struct ArchiveNamesTests {
    @Test func namesThatAreNotUTF8AreDOSText() {
        #expect(ArchiveNames.decode([0x8E, 0x70, 0x66, 0x65, 0x6C]) == "Äpfel")
        #expect(ArchiveNames.decode(Array("Äpfel テスト".utf8)) == "Äpfel テスト")
        #expect(ArchiveNames.decode([]) == "")
        for byte in UInt8.min...UInt8.max { #expect(!ArchiveNames.decode([byte, 0xFF]).isEmpty) }
    }

    /// Compared as bytes: Swift's `==` calls an NFC and an NFD string equal.
    @Test(arguments: [
        ("cafe\u{301}.txt", "caf\u{E9}.txt"), ("caf\u{E9}.txt", "caf\u{E9}.txt"),
        ("u\u{308}ni\u{308}code", "\u{FC}n\u{EF}code"), ("\u{1112}\u{1161}\u{11AB}", "\u{D55C}"),
    ])
    func namesComeOutInNFC(name: String, expected: String) throws {
        #expect(Array(ArchiveNames.decode(Array(name.utf8)).utf8) == Array(expected.utf8))
        #expect(try ArchiveNames.components(Array(name.utf8)).map { Array($0.utf8) } == [Array(expected.utf8)])
    }

    @Test func aDOSNameIsNFCToo() {
        for byte in UInt8(0x80)...0xFF {
            let name = ArchiveNames.decode([byte, 0xFF])
            #expect(Array(name.utf8) == Array(name.precomposedStringWithCanonicalMapping.utf8))
        }
    }

    @Test(arguments: [
        (["__MACOSX", "a"], true), (["__MACOSX"], true), (["D", ".DS_Store"], false), (["D", "._a.txt"], true),
        ([".DS_Store"], false), (["D", "a.txt"], false), (["D", "__MACOSX"], false), ([".hidden"], false),
        (["._"], false), (["_.a"], false), (["D", "._\u{301}a"], true), (["__MACOSX", "D", "a"], true),
    ])
    func macMetadataIsKnown(components: [String], expected: Bool) {
        #expect(ArchiveNames.isMacMetadata(components) == expected)
    }
}
