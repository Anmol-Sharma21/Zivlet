import TestSupport
import ZivletCore

@testable import ZivletEngineKit

/// Generated entries with every trick of the other suites in them; one seed always gives the same ones.
enum HostileEntries {
    private static let parts = [
        "..", ".", "", "a", "A", "a 2", "cafe\u{301}", "caf\u{E9}", "ß", "SS", "\u{202E}", "C:", "x\0", "\u{301}",
        "..namedfork", "/", "\\", "b.txt", "B.TXT", "b 2.txt", "._b.txt", "__MACOSX", "~", "\u{FE0F}",
        String(repeating: "n", count: 255),
        String(repeating: "N", count: 255), "...", " ",
    ]
    private static let kinds: [ArchiveEntry.Kind] = [.file, .file, .file, .file, .folder, .symlink, .hardlink, .fifo]

    static func make(_ count: Int, seed: UInt64) -> [ArchiveEntry] {
        var random = SplitMix64(seed: seed)
        func path() -> [UInt8] {
            let length = Int.random(in: 1...5, using: &random)
            let separators = ["/", "/", "\\"]
            return (0..<length).flatMap { _ in
                Array(
                    (parts[Int.random(in: 0..<parts.count, using: &random)]
                        + separators[Int.random(in: 0..<separators.count, using: &random)]).utf8)
            }.dropLast(Bool.random(using: &random) ? 1 : 0) + []
        }
        return (0..<count).map { _ in
            ArchiveEntry(
                path: path(), kind: kinds[Int.random(in: 0..<kinds.count, using: &random)], mode: 0o7777,
                size: Int64.random(in: 0...1, using: &random), linkTarget: path())
        }
    }
}
