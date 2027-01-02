import ZivletCore

/// Counts what one archive leaves out. Whether a `._` file belongs to an item is only known at the end, since tar puts
/// it before the item and Finder's ZIPs after.
struct ArchiveSkipTally: Sendable {
    private static let metadataFolder = "__MACOSX"
    private static let companionPrefix = "._"

    private var counts = SkippedItems()
    /// The path each left-out metadata file describes; nil when its own path cannot be one's.
    private var described: [String?] = []
    /// Every path the archive writes, with the folders on the way, as the archive spells them.
    private var paths: Set<String> = []

    var items: SkippedItems {
        let companions = described.count { $0.map(paths.contains) ?? false }
        return counts.adding(.companion, count: companions).adding(.metadata, count: described.count - companions)
    }

    mutating func wrote(_ parts: [String]) {
        var path = parts
        // A folder that is known has its own folders known too.
        while !path.isEmpty, paths.insert(path.joined(separator: "/")).inserted { path.removeLast() }
    }

    mutating func skipped(_ reason: ArchiveSkipReason, _ parts: [String], isFolder: Bool) {
        switch reason {
        case .link: counts = counts.adding(.link)
        case .reference: counts = counts.adding(.reference)
        case .node: counts = counts.adding(.special)
        case .outside, .badName: counts = counts.adding(.unsafeName)
        case .tooLong: counts = counts.adding(.longName)
        case .root: break
        case .clutter:
            // The folders in `__MACOSX` hold nothing themselves.
            if isFolder, parts.first == Self.metadataFolder { break }
            described.append(Self.subject(of: parts))
        }
    }

    /// `D/._a` and `__MACOSX/D/._a` describe `D/a`.
    private static func subject(of parts: [String]) -> String? {
        let path = parts.first == metadataFolder ? Array(parts.dropFirst()) : parts
        guard let name = path.last, name.utf8.starts(with: companionPrefix.utf8),
            name.utf8.count > companionPrefix.utf8.count
        else { return nil }
        let item = String(Substring(name.utf8.dropFirst(companionPrefix.utf8.count)))
        return (path.dropLast() + [item]).joined(separator: "/")
    }
}
