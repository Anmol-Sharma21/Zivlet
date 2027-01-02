import Darwin
import Foundation

/// Entry names, from raw bytes to safe parts. Everything here compares Unicode scalars, never Swift
/// characters: "/" followed by a combining mark is one `Character`, unequal to "/", but still a separator on disk.
public enum ArchiveNames {
    /// NFC can be a third of the stored bytes, hardly less; a name longer than this cannot fit once normalised.
    private static let maxStoredBytes = ArchiveLimits.maxPathBytes * 4
    private static let bidiControls: [ClosedRange<Unicode.Scalar>] = ["\u{202A}"..."\u{202E}", "\u{2066}"..."\u{2069}"]
    /// Opens a file's resource fork as if the file were a folder.
    private static let forkPart = "..namedfork"
    private static let companionPrefix = "._"

    /// What exFAT and FAT take for a character they have no room for (measured on macOS 27.2.1, in every place of a name):
    /// U+F001–F01F for the control characters, and the next ten for these. U+F000 and U+F02A are one on exFAT.
    private static let standIns: ClosedRange<Unicode.Scalar> = "\u{F000}"..."\u{F02A}"
    private static let stoodFor = Array("\"*:<>?\\| .\u{F000}".unicodeScalars)
    private static let firstStoodFor: UInt32 = 0xF020

    private static let cp437 = String.Encoding(
        rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosLatinUS.rawValue)))

    /// UTF-8 when the bytes are valid UTF-8, else DOS text (CP437). Always NFC.
    public static func decode(_ bytes: [UInt8]) -> String {
        let text =
            String(validating: bytes, as: UTF8.self) ?? String(data: Data(bytes), encoding: cp437)
            ?? String(decoding: bytes, as: UTF8.self)
        return nfc(text)
    }

    public static func nfc(_ name: String) -> String { name.precomposedStringWithCanonicalMapping }

    /// The parts of a path, each one safe file name; empty for the root itself. Throws why the path is refused.
    public static func components(_ path: [UInt8]) throws(ArchiveSkipReason) -> [String] {
        guard path.count <= maxStoredBytes else { throw .tooLong }
        let scalars = Array(decode(path).unicodeScalars)
        guard !scalars.contains(where: { $0.properties.generalCategory == .control }) else { throw .badName }
        if let first = scalars.first, isSeparator(first) { throw .outside }
        let parts = scalars.split(whereSeparator: isSeparator).map(Array.init).filter { $0 != ["."] }
        if let first = parts.first, isDrive(first), parts.count > 1 || scalars.last.map(isSeparator) == true {
            throw .outside
        }
        var names: [String] = []
        for part in parts {
            guard part != [".", "."], !isForkPart(part) else { throw .outside }
            let name = text(part.map { isBidiControl($0) ? "-" : $0 })
            guard name.utf8.count <= ArchiveLimits.maxNameBytes else { throw .tooLong }
            guard !isLostOnFAT(name) else { throw .badName }
            names.append(name)
        }
        return names
    }

    /// A link's target as text, spelled as the names are; where it leads is for `LinkTree`.
    static func linkTarget(_ target: [UInt8]) -> String? {
        guard !target.isEmpty, target.count < Int(PATH_MAX), let text = String(validating: target, as: UTF8.self),
            !text.utf8.contains(0)
        else { return nil }
        return nfc(text)
    }

    /// "dir/" and "dir\": how a DOS-made ZIP marks a folder.
    static func endsWithSeparator(_ path: [UInt8]) -> Bool {
        path.last == UInt8(ascii: "/") || path.last == UInt8(ascii: "\\")
    }

    /// Two names with one key may be one file on a Mac's disk, and no disk we know of has one file for two keys
    /// (`DiskNamesTests`). APFS folds case fully ("ß" is "ss"), HFS+ skips invisible characters and has Georgian capitals
    /// of its own, and FAT does not mind the order of marks and has stand-ins: the key does all of it. Where it is stricter than the disk, a
    /// name only gets a number. What a name leads to is never looked up by it.
    static func key(_ name: String) -> String {
        if name.utf8.allSatisfy({ $0 < 0x80 }) { return name.lowercased() }  // Nearly every name, and far cheaper.
        let visible = withoutStandIns(
            text(name.unicodeScalars.filter { !$0.properties.isDefaultIgnorableCodePoint }))
        // Decomposed between the steps, or a mark that becomes a letter ("ͅ" is "ι") would land in another place.
        let folded = nfd(nfd(nfd(nfd(visible).lowercased()).uppercased()).lowercased())
        return text(sortingMarks(folded.unicodeScalars.map(georgian)))
    }

    /// Whether exFAT or FAT would take a character of the name for another one.
    static func hasStandIn(_ name: String) -> Bool { name.unicodeScalars.contains { standIns.contains($0) } }

    /// Whether exFAT or FAT would store the name as a second "." or "..", which no listing shows, or as one with U+F000,
    /// where a listed name ends.
    static func isLostOnFAT(_ name: String) -> Bool {
        guard hasStandIn(name) else { return false }
        let stored = withoutStandIns(name)
        return [".", ".."].contains(stored) || stored.lowercased() == forkPart
            || stored.unicodeScalars.contains(standIns.lowerBound)
    }

    /// The name as exFAT and FAT see it.
    public static func withoutStandIns(_ name: String) -> String {
        guard hasStandIn(name) else { return name }
        return text(
            name.unicodeScalars.map { scalar in
                guard standIns.contains(scalar), scalar != standIns.lowerBound else { return scalar }
                guard scalar.value >= firstStoodFor else {
                    return Unicode.Scalar(scalar.value - standIns.lowerBound.value) ?? scalar
                }
                return stoodFor[Int(scalar.value - firstStoodFor)]
            })
    }

    private static func nfd(_ name: String) -> String { name.decomposedStringWithCanonicalMapping }

    /// HFS+ has the old capitals (U+10A0) for the letters at U+10D0; Unicode has others for them (U+2D00) since.
    private static func georgian(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        let letters: UInt32 = 0x10D0
        for first: UInt32 in [0x10A0, 0x2D00] where (first..<first + 0x30).contains(scalar.value) {
            return Unicode.Scalar(letters + scalar.value - first) ?? scalar
        }
        return scalar
    }

    /// Each run of marks, and of the vowels and finals of a Korean syllable, in the order of their numbers. Beside Korean
    /// an iota moves too: it may have been the mark below a letter (U+0345), which folding has made a letter.
    private static func sortingMarks(_ scalars: [Unicode.Scalar]) -> [Unicode.Scalar] {
        var sorted: [Unicode.Scalar] = []
        var marks: [Unicode.Scalar] = []
        let movesIota = scalars.contains(where: isKoreanEnding)
        for scalar in scalars {
            if isMark(scalar) || movesIota && scalar == "\u{3B9}" {
                marks.append(scalar)
            } else {
                sorted += marks.sorted()
                marks = []
                sorted.append(scalar)
            }
        }
        return sorted + marks.sorted()
    }

    private static func isMark(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: true
        default: isKoreanEnding(scalar)
        }
    }

    private static func isKoreanEnding(_ scalar: Unicode.Scalar) -> Bool {
        (0x1160...0x11FF).contains(scalar.value) || (0xD7B0...0xD7FF).contains(scalar.value)
    }

    /// The AppleDouble files macOS packs beside what they describe: `._name`, and everything in `__MACOSX/`. Compared
    /// by bytes: "._" and a combining mark after it are not two `Character`s. On exFAT a stand-in makes one too.
    static func isMacMetadata(_ components: [String]) -> Bool {
        components.first == "__MACOSX"
            || components.lazy.map(withoutStandIns).contains {
                $0.utf8.starts(with: companionPrefix.utf8) && $0.utf8.count > companionPrefix.utf8.count
            }
    }

    private static func isSeparator(_ scalar: Unicode.Scalar) -> Bool { scalar == "/" || scalar == "\\" }

    private static func isBidiControl(_ scalar: Unicode.Scalar) -> Bool {
        bidiControls.contains { $0.contains(scalar) }
    }

    /// "C:", which is a drive only when a separator follows; a Mac's file may be named "a:b".
    private static func isDrive(_ part: [Unicode.Scalar]) -> Bool {
        part.count == 2 && part[1] == ":" && part[0].isASCII && part[0].properties.isAlphabetic
    }

    private static func isForkPart(_ part: [Unicode.Scalar]) -> Bool { text(part).lowercased() == forkPart }

    private static func text(_ scalars: [Unicode.Scalar]) -> String {
        String(String.UnicodeScalarView(scalars))
    }
}
