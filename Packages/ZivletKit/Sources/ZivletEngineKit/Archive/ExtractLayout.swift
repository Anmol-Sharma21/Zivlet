import ZivletCore

/// What an extraction publishes: the archive's one top item under its own name, so `Photos.zip`
/// gives `Photos` and not `Photos Extracted/Photos`, or the whole folder.
public enum ExtractLayout: Sendable, Equatable {
    /// This item of the staged folder, a file or a folder.
    case item(String)
    /// The staged folder, named `<base> Extracted`.
    case wholeFolder

    private static let finderFile = ".DS_Store"

    /// `written` are the destinations that are on disk now. When Finder's own file is all there is, throws
    /// what was left out (Mac metadata when nothing else was), and `archiveDamaged` when there is nothing at all.
    public static func decide(
        written: [ArchiveDestination], skipped: SkippedItems = SkippedItems(), isSmart: Bool = true
    )
        throws(JobError) -> ExtractLayout
    {
        let tops = Set(written.lazy.compactMap(\.parts.first))
        guard tops.contains(where: { $0 != finderFile }) else {
            if !skipped.isEmpty { throw .nothingToExtract(skipped) }
            throw tops.isEmpty ? .unsupportedInput(.archiveDamaged) : .nothingToExtract(SkippedItems([.companion: 1]))
        }
        return (isSmart ? soleItem(among: tops) : nil).map(ExtractLayout.item) ?? .wholeFolder
    }

    /// The one item that may be published without its folder, given every name at the top of it; the publisher asks the
    /// same of what is on disk. Only Finder's file beside it does not count, since that is dropped then. A hidden item
    /// published alone would not be seen, and beside an archive in the home folder a shell would obey it (`.zshenv`,
    /// `.ssh`).
    public static func soleItem(among tops: some Sequence<String>) -> String? {
        let items = tops.filter { $0 != finderFile }
        guard items.count == 1, let item = items.first, !isHidden(item) else { return nil }
        return item
    }

    /// By the key, which leaves out the characters HFS+ does not see: "\u{200C}.zshenv" is `.zshenv` there.
    private static func isHidden(_ name: String) -> Bool {
        let first = ArchiveNames.key(name).utf8.first
        return first == nil || first == UInt8(ascii: ".")
    }
}
