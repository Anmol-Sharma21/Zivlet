import Foundation

/// A RAR volume's name, `Set.part01.rar`: which set it belongs to and which part it is.
public struct RARVolumeName: Sendable, Equatable {
    /// The name without the part, as the file spells it.
    public let base: String
    /// From 1.
    public let part: Int

    private static let maxDigits = 5

    public init?(fileName: String) {
        let pieces = fileName.split(separator: ".", omittingEmptySubsequences: false)
        guard pieces.count >= 3, pieces[pieces.count - 1].lowercased() == "rar" else { return nil }
        let word = pieces[pieces.count - 2].lowercased()
        let digits = word.dropFirst("part".count)
        guard word.hasPrefix("part"), (1...Self.maxDigits).contains(digits.count),
            digits.utf8.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }), let part = Int(digits),
            part > 0
        else { return nil }
        base = pieces.dropLast(2).joined(separator: ".")
        self.part = part
    }
}
