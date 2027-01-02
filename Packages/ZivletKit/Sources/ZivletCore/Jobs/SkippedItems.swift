/// How many items an extraction left out, by reason. The worker counts them and the result card tells the user.
public struct SkippedItems: Sendable, Hashable {
    /// The raw values travel between the worker and the app.
    public enum Reason: String, Sendable, CaseIterable {
        /// A symbolic link, or a hardlink to nothing in the archive.
        case link
        /// A device, a pipe or a socket.
        case special
        /// A name that leads out of the folder, or that no file should have.
        case unsafeName
        case longName
        /// The disk would not take it.
        case refusedByDisk
        /// A `._` file, or one in `__MACOSX`, that describes nothing in the archive: it may be the user's own.
        case metadata
        /// The same beside the item it describes, as in nearly every archive made on a Mac.
        case companion
        /// No item at all: the archive stops without its end mark, so whatever came after that is missing.
        case missingEnd
        /// No item either: the file goes on after the archive's end, as two that were joined do.
        case trailingData
        /// Nor is this: another ZIP stands before the one that was read.
        case leadingData
        /// Nor this: a disc image has a second list of files, which Zivlet cannot read, and more may be in that one.
        case otherFileList
        /// A file in a ZIP that the typed password does not open, though it opens others: it has another one, or it is
        /// damaged, and the old encryption cannot tell which.
        case otherPassword
        /// A file without data of its own: it says which other file has the same.
        case reference
        /// A file that was kept: nothing could tell whether its data is as it was packed.
        case unchecked
        /// Another that was kept, without contents, though it may have had some that were not found or cannot be kept.
        case empty
        /// And one more that was kept: its name was taken, so it got a number.
        case renamed
    }

    /// More than any archive can hold, and few enough that sums never overflow.
    private static let maxCount = Int(Int32.max)

    private let counts: [Reason: Int]

    /// Zero and less counts as nothing.
    public init(_ counts: [Reason: Int] = [:]) {
        self.counts = counts.filter { $0.value > 0 }.mapValues { min($0, Self.maxCount) }
    }

    public subscript(reason: Reason) -> Int { counts[reason] ?? 0 }
    public var isEmpty: Bool { counts.isEmpty }
    public var total: Int { counts.values.reduce(0, +) }

    /// Whether something of the archive may be in neither the result nor known to be right, so that the archive should be
    /// kept until someone has looked. A Mac's metadata beside an item that came out, and a new name, are no such thing.
    public var mayBeIncomplete: Bool { counts.keys.contains { $0 != .companion && $0 != .renamed } }

    public func adding(_ reason: Reason, count: Int = 1) -> SkippedItems { adding(SkippedItems([reason: count])) }

    public func adding(_ other: SkippedItems) -> SkippedItems {
        SkippedItems(counts.merging(other.counts, uniquingKeysWith: +))
    }
}

/// As `{"link": 2}`. A count that is negative, or has a reason this build does not know, is refused: leaving it out
/// would hide a loss.
extension SkippedItems: Codable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        var counts: [Reason: Int] = [:]
        for (name, count) in try container.decode([String: Int].self) {
            guard let reason = Reason(rawValue: name), count >= 0 else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Bad count of skipped items")
            }
            counts[reason] = count
        }
        self.init(counts)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(Dictionary(uniqueKeysWithValues: counts.map { ($0.key.rawValue, $0.value) }))
    }
}
