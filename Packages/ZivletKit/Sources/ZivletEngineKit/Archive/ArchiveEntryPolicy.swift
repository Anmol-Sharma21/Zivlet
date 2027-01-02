import Foundation
import ZivletCore

/// Decides what happens to each entry of one archive, in order: where it may be written, or why it
/// is left out. Pure: it touches no disk. It is the first of two walls; the writer still refuses to follow links.
/// One value serves one archive, because a name's fate depends on the names before it.
public struct ArchiveEntryPolicy: Sendable {
    static let defaultMaxItems = ArchiveLimits.maxEntries
    private static let allowedBits: UInt16 = 0o755
    private static let ownerFolderBits: UInt16 = 0o700
    private static let ownerFileBits: UInt16 = 0o600

    /// A symbolic link that waits for everything else to be known.
    private struct WaitingLink {
        let parts: [String]
        let target: String
        let permissions: UInt16
    }

    /// A link that may be made.
    public struct Link: Sendable, Equatable {
        /// Which of the archive's `.link` decisions this was, from 0.
        public let number: Int
        /// Which link of the `LinkTree` it is.
        public let index: Int
        public let destination: ArchiveDestination
        public let target: String
    }

    private let rootBytes: Int
    private var names: ArchiveNamespace
    private var tally = ArchiveSkipTally()
    /// Files by the path the archive gives them, for the hardlinks that name them.
    private var files: [String: ArchiveDestination] = [:]
    private var waiting: [WaitingLink] = []

    /// What was left out so far; final once every entry was decided, since a `._` file may come before its item, and
    /// `finishLinks` was called.
    public var skipped: SkippedItems {
        tally.items.adding(.renamed, count: names.renamedCount).adding(.link, count: waiting.count)
    }

    /// How many names were folded so far (`ArchiveNamespace.keyCount`).
    var keyCount: Int { names.keyCount }

    /// `root` is the folder the entries go into; it only counts towards the path limit here.
    public init(root: URL) { self.init(root: root, maxItems: Self.defaultMaxItems) }

    init(root: URL, maxItems: Int) {
        rootBytes = root.path.utf8.count
        names = ArchiveNamespace(maxItems: maxItems)
    }

    /// Throws when the archive creates too many items, folders it only implies included.
    public mutating func decide(_ entry: ArchiveEntry) throws(JobError) -> EntryDecision {
        let named = Result { () throws(ArchiveSkipReason) in try ArchiveNames.components(entry.path) }
        let parts = (try? named.get()) ?? []
        let decision = try decide(entry, named)
        switch decision {
        case .write, .copy: tally.wrote(parts)
        case .link: break
        case .skip(let reason): tally.skipped(reason, parts, isFolder: Self.isFolder(entry))
        }
        return decision
    }

    private mutating func decide(_ entry: ArchiveEntry, _ named: Result<[String], ArchiveSkipReason>)
        throws(JobError) -> EntryDecision
    {
        let source = entry.kind == .hardlink ? linked(entry) : nil
        // The name is this entry's from now on, also when it is left out: a later hardlink must not get an older twin.
        if case .success(let parts) = named { files[Self.joined(parts)] = nil }
        switch entry.kind {
        case .reference: return .skip(.reference)
        case .fifo, .characterDevice, .blockDevice, .socket, .unknown: return .skip(.node)
        case .file, .folder, .hardlink, .symlink: break
        }
        let parts: [String]
        do { parts = try named.get() } catch { return .skip(error) }
        guard !parts.isEmpty else { return .skip(Self.isRoot(entry) ? .root : .badName) }
        if let reason = refusal(of: parts) { return .skip(reason) }
        if entry.kind == .symlink { return link(entry, parts) }
        guard entry.kind == .hardlink else { return try write(entry, parts) }
        guard let source else { return .skip(.link) }
        return try copy(of: source, to: parts)
    }

    /// The archive's own folder, as tar writes it: "." or "./". A file, or an entry without a name, is not that.
    private static func isRoot(_ entry: ArchiveEntry) -> Bool {
        isFolder(entry) && entry.path.first == UInt8(ascii: ".")
    }

    private func refusal(of parts: [String]) -> ArchiveSkipReason? {
        // On a volume without extended attributes `._a` is `a`'s metadata: a packed one could say that `a` is safe.
        if ArchiveNames.isMacMetadata(parts) { return .clutter }
        return parts.count <= ArchiveLimits.maxDepth && fits(parts) ? nil : .tooLong
    }

    private mutating func write(_ entry: ArchiveEntry, _ parts: [String]) throws(JobError) -> EntryDecision {
        let isFolder = Self.isFolder(entry)
        let path = isFolder ? try names.folder(parts) : try names.file(parts)
        guard fits(path) else { return .skip(.tooLong) }
        let destination = ArchiveDestination(
            relativePath: Self.joined(path), isFolder: isFolder,
            permissions: Self.permissions(entry.mode, isFolder: isFolder))
        if !isFolder { files[Self.joined(parts)] = destination }
        return .write(destination)
    }

    private mutating func copy(of source: ArchiveDestination, to parts: [String]) throws(JobError) -> EntryDecision {
        let path = try names.file(parts)
        guard fits(path) else { return .skip(.tooLong) }
        let destination = ArchiveDestination(
            relativePath: Self.joined(path), isFolder: false, permissions: source.permissions)
        files[Self.joined(parts)] = destination
        return .copy(of: source, to: destination)
    }

    /// An encrypted entry's target is not readable text.
    private mutating func link(_ entry: ArchiveEntry, _ parts: [String]) -> EntryDecision {
        guard !entry.isEncrypted, let target = entry.linkTarget.flatMap(ArchiveNames.linkTarget) else {
            return .skip(.link)
        }
        waiting.append(
            WaitingLink(
                parts: parts, target: target, permissions: Self.permissions(entry.mode, isFolder: false)))
        return .link
    }

    /// The links of an archive that is written or read: see the other one. No disk is asked here, so what keeps them
    /// inside is that a target has the very name of its item, and that no two items have names that a disk could take for
    /// one (`ArchiveNames.key`).
    public mutating func finishLinks(among written: [ArchiveDestination]) throws(JobError) -> [Link] {
        try finishLinks(among: written, isPublished: false) { _, _ in [] }
    }

    /// Call once, after the last entry: the links to make now, when nothing else will be written. `written` is what is
    /// there. A link whose name something else has is left out, so nothing ever lies behind one. `isPublished`: of an
    /// extraction with one item only that item is published (`ExtractLayout`), and its links must stay in it. `make` makes
    /// links and returns the `index` of each that the disk refused or leads elsewhere. What is returned may stay; of what
    /// was made, the rest must go again.
    public mutating func finishLinks(
        among written: [ArchiveDestination], isPublished: Bool,
        _ make: ([Link], LinkTree) throws(JobError) -> Set<Int>
    ) throws(JobError) -> [Link] {
        guard !waiting.isEmpty else { return [] }
        let links = waiting
        waiting = []
        var tree = LinkTree()
        for item in written { _ = tree.add(item.parts, isFolder: item.isFolder) }
        let placed = try place(links, in: &tree)
        func select(without refused: Set<Int>) -> [Link] {
            let kept = tree.linksInside(without: refused).map { placed[$0] }
            let tops = Set((written + kept.map(\.destination)).lazy.compactMap(\.parts.first))
            guard isPublished, let sole = ExtractLayout.soleItem(among: tops) else { return kept }
            return tree.linksInside(sole, without: refused).map { placed[$0] }
        }
        let first = select(without: [])
        let refused = try make(first, tree)
        let made = Set(first.map(\.index))
        let kept = refused.isEmpty ? first : select(without: refused).filter { made.contains($0.index) }
        count(links, kept: Set(kept.map(\.number)))
        return kept
    }

    private mutating func place(_ links: [WaitingLink], in tree: inout LinkTree) throws(JobError) -> [Link] {
        var placed: [Link] = []
        for (number, link) in links.enumerated() {
            guard let path = try names.link(link.parts), fits(path), tree.addLink(path, to: Array(link.target.utf8))
            else { continue }
            let destination = ArchiveDestination(
                relativePath: Self.joined(path), isFolder: false, permissions: link.permissions)
            placed.append(Link(number: number, index: placed.count, destination: destination, target: link.target))
        }
        return placed
    }

    private mutating func count(_ links: [WaitingLink], kept: Set<Int>) {
        for (number, link) in links.enumerated() {
            if kept.contains(number) {
                tally.wrote(link.parts)
            } else {
                tally.skipped(.link, link.parts, isFolder: false)
            }
        }
    }

    /// A hardlink only ever names a file this archive has already written.
    private func linked(_ entry: ArchiveEntry) -> ArchiveDestination? {
        guard let target = entry.linkTarget, let parts = try? ArchiveNames.components(target) else { return nil }
        return files[Self.joined(parts)]
    }

    private static func joined(_ parts: [String]) -> String { parts.joined(separator: "/") }

    /// The stored bits, but the owner can always read, change and delete the item, and nobody else can change it.
    private static func permissions(_ mode: UInt16, isFolder: Bool) -> UInt16 {
        mode & allowedBits | (isFolder ? ownerFolderBits : ownerFileBits)
    }

    private static func isFolder(_ entry: ArchiveEntry) -> Bool {
        entry.kind == .folder || (ArchiveNames.endsWithSeparator(entry.path) && (entry.size ?? 0) == 0)
    }

    /// The whole path, with the "/" before each part.
    private func fits(_ parts: [String]) -> Bool {
        parts.reduce(rootBytes) { $0 + 1 + $1.utf8.count } <= ArchiveLimits.maxPathBytes
    }
}
