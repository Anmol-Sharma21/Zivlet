import Darwin
import Foundation

/// Names that FAT and exFAT list in another form than they were written in, and what macOS's own tools do with them.
/// Foundation writes them decomposed there, so a test that means another form has to write with `open` and `mkdir`.
public enum AccentedNames {
    public static let all = [
        "R\u{E9}sum\u{E9}", "\u{30AC}\u{30D1}", "\u{D55C}\u{AE00}", "\u{929}", "Re\u{301}sume\u{301} b",
        "\u{E9}e\u{301} m",
        String(repeating: "\u{D55C}", count: 80),
    ]
    /// An accent and then a bare Korean vowel: these drives list the two in an order that is not Unicode's, so other tools
    /// cannot remove it from exFAT in any form that Unicode gives it. Zivlet must still clean up after an archive with it.
    public static let misordered = "za\u{342}\u{1161}\u{200C}"

    /// Devanagari letters with a dot, which Unicode never composes again. FAT does not find a file by them at all once it
    /// was written so, whoever asks.
    public static let nukta = "\u{958}\u{95C}"

    /// Hindi words with a dotted letter and then a vowel sign, as in "film". These drives list the two marks swapped, which
    /// is another text in Unicode. exFAT then lets `rm` remove neither.
    public static let swapped = ["\u{95E}\u{93F}\u{932}\u{94D}\u{92E}", "\u{915}\u{93C}\u{93F}"]

    /// The name an entry was given, which is not always the one the drive lists.
    public static func written(_ url: URL) -> String? {
        let file = open(url.path, O_EVTONLY | O_SYMLINK)
        guard file >= 0 else { return nil }
        defer { close(file) }
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(file, F_GETPATH, &path) == 0 else { return nil }
        let text = String(decoding: path.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
        return (text as NSString).lastPathComponent
    }

    /// The same of everything in a folder.
    public static func writtenNames(_ folder: URL) throws -> Set<String> {
        Set(try listing(folder).map { written(folder.appending(path: $0)) ?? "not found: \($0)" })
    }

    public static func makeFile(_ path: String) -> Bool {
        let file = open(path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
        guard file >= 0 else { return false }
        defer { close(file) }
        return write(file, "data", 4) == 4
    }

    public static func makeFolder(_ path: String) -> Bool { mkdir(path, 0o700) == 0 }

    /// What `rm -rf` leaves of a path that the volume itself listed.
    public static func rmLeaves(_ name: String, in folder: URL) throws -> [String] {
        let rm = Process()
        rm.executableURL = URL(fileURLWithPath: "/bin/rm")
        rm.arguments = ["-rf", folder.path + "/" + name]
        try rm.run()
        rm.waitUntilExit()
        return try listing(folder).filter { $0 == name }
    }

    public static func listing(_ folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { !$0.hasPrefix("._") && !$0.hasPrefix(".fseventsd") && $0 != ".Trashes" }.sorted()
    }
}
