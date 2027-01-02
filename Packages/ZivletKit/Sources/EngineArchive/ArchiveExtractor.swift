import Darwin
import Foundation
import ZivletCore
import ZivletEngineKit

/// Unpacks one archive into the job's staged folder. Every name goes through `ArchiveEntryPolicy`, every byte
/// through `ArchiveBudget`, and `TreeWriter` follows no link; what may not be written is left out and counted. One value
/// does one attempt.
final class ArchiveExtractor {
    struct Result {
        let written: [ArchiveDestination]
        let skipped: SkippedItems
        /// What the reader noticed about the archive itself.
        let findings: SkippedItems
    }

    /// Where an attempt writes.
    struct Target {
        let folder: URL
        /// The longest path the folder may get once it is published.
        let published: URL
        let freeBytes: Int64
        var link: TreeWriter.LinkCall = { symlinkat($0, $1, $2) }
    }

    /// A file to make, or a further name of one.
    private struct Item {
        let destination: ArchiveDestination
        let permissions: UInt16
        let modified: timespec
    }

    private static let permissionBits: UInt16 = 0o777
    private static let filePermissions: UInt16 = 0o644
    private static let folderPermissions: UInt16 = 0o755

    private let source: ArchiveSource
    private let password: JobSecret?
    private let tree: TreeWriter
    private let flag: CancellationFlag
    private let progress: ProgressSink
    private var policy: ArchiveEntryPolicy
    private var budget: ArchiveBudget
    private var written: [ArchiveDestination] = []
    private var paths: Set<String> = []
    private var refusedCount = 0
    private var openedCount = 0
    private var late = LateContents<Item>()
    private var emptyCount = 0
    /// The dates of the links, in the archive's order.
    private var linkDates: [timespec] = []

    init(
        _ source: ArchiveSource, password: JobSecret?, into target: Target, flag: CancellationFlag,
        progress: ProgressSink
    ) throws(JobError) {
        self.source = source
        self.password = password
        self.flag = flag
        self.progress = progress
        tree = try TreeWriter(target.folder, link: target.link)
        let paths = [target.folder, target.published]
        let longest = paths.max { $0.path.utf8.count < $1.path.utf8.count } ?? target.folder
        policy = ArchiveEntryPolicy(root: longest)
        budget = ArchiveBudget(archiveBytes: source.byteCount, freeBytes: target.freeBytes)
    }

    func run() throws(JobError) -> Result {
        let reader = try source.open(password, flag: flag)
        while let header = try reader.next() {
            if flag.isCancelled { throw .cancelled }
            try budget.beginEntry(packedSize: nil, isMetadata: header.entry.isMacMetadata)
            try extract(header, from: reader)
            progress.report(reader.byteCount > 0 ? min(1, Double(reader.consumed) / Double(reader.byteCount)) : 1)
        }
        try finishLate()
        try makeLinks()
        try tree.finishFolders()
        return Result(
            written: written,
            skipped: policy.skipped.adding(.refusedByDisk, count: refusedCount),
            findings: reader.findings.adding(.empty, count: emptyCount))
    }

    /// Last of all, so nothing is ever written through one. One that the disk refuses, or leads elsewhere than its names
    /// say, goes again, with those that lead through it.
    private func makeLinks() throws(JobError) {
        var made: [ArchiveEntryPolicy.Link] = []
        let kept = try policy.finishLinks(among: written, isPublished: true) { links, names throws(JobError) in
            var refused: Set<Int> = []
            for link in links {
                if flag.isCancelled { throw .cancelled }
                if try tree.makeLink(link.destination, to: link.target, modified: linkDates[link.number]) {
                    made.append(link)
                } else {
                    refused.insert(link.index)
                }
            }
            return refused.union(try tree.misled(made.map(\.index), of: names, flag))
        }
        let numbers = Set(kept.map(\.number))
        for link in made where !numbers.contains(link.number) { try tree.removeLink(link.destination) }
        try tree.removeEmptyLinkFolders()
        for link in kept { note(link.destination, isWritten: true) }
    }

    private func extract(_ header: LibArchiveReader.Header, from reader: LibArchiveReader) throws(JobError) {
        let entry = source.entry(header)
        guard (entry.size ?? 0) >= 0 else { throw .unsupportedInput(.archiveDamaged) }
        switch try policy.decide(entry) {
        case .write(let destination) where destination.isFolder:
            try discard(entry, from: reader)
            let isMade = try tree.makeFolder(
                destination, permissions: permissions(destination, entry), modified: modified(header))
            note(destination, isWritten: isMade)
        case .write(let destination):
            let item = item(destination, header, entry)
            if header.linkCount > 1, entry.size == 0 {
                return late.begin(item, path: destination.relativePath, linkCount: header.linkCount)
            }
            try unlocking(entry, from: reader) { () throws(JobError) in try writeFile(item, entry, from: reader) }
        case .copy(let file, let destination):
            try writeLink(item(destination, header, entry), entry, of: file, from: reader)
        case .skip: try discard(entry, from: reader)
        case .link:
            linkDates.append(modified(header))
            try discard(entry, from: reader)
        }
    }

    private func note(_ destination: ArchiveDestination, isWritten: Bool) {
        guard isWritten else {
            refusedCount += 1
            return
        }
        guard paths.insert(destination.relativePath).inserted else { return }
        written.append(destination)
    }

    /// Once the password has opened a file it is right, and a later failure is not its fault. The old encryption's check
    /// may pass for a wrong one, so then nobody can tell.
    private func unlocking(
        _ entry: ArchiveEntry, from reader: LibArchiveReader, _ write: () throws(JobError) -> Void
    ) throws(JobError) {
        do throws(JobError) {
            try write()
        } catch {
            guard entry.isEncrypted, error == .wrongPassword, openedCount > 0 || reader.hasSeemedToOpen else {
                throw error
            }
            throw .unsupportedInput(.damagedOrOtherPassword)
        }
        if entry.isEncrypted { openedCount += 1 }
    }

    private func writeFile(
        _ item: Item, _ entry: ArchiveEntry, from reader: LibArchiveReader
    ) throws(JobError) {
        let isWritten = try tree.makeFile(
            item.destination, permissions: item.permissions, modified: item.modified
        ) { file throws(JobError) in
            try EntryData(reader: reader, flag: flag).copy(size: entry.size, budget: &budget) {
                bytes throws(JobError) in try tree.write(bytes, to: file)
            }
        }
        note(item.destination, isWritten: isWritten)
        if !isWritten { try discard(entry, from: reader) }
    }

    /// cpio, and some tar files, put the contents on the link's own entry; the names before it may still need them.
    private func writeLink(
        _ item: Item, _ entry: ArchiveEntry, of file: ArchiveDestination, from reader: LibArchiveReader
    ) throws(JobError) {
        guard (entry.size ?? 0) > 0 else {
            guard !late.add(item, to: file.relativePath) else { return }
            return try copy(file, to: item, from: reader)
        }
        try writeFile(item, entry, from: reader)
        for name in late.take(file.relativePath) { try copy(item.destination, to: name, from: reader) }
    }

    /// Names whose contents never came.
    private func finishLate() throws(JobError) {
        let (empty, unknown) = late.rest()
        for item in empty + unknown {
            let isWritten = try tree.makeFile(
                item.destination, permissions: item.permissions, modified: item.modified
            ) { _ in }
            note(item.destination, isWritten: isWritten)
        }
        emptyCount = unknown.count
    }

    /// A hardlink becomes a file of its own, so that no two published files change together.
    private func copy(_ original: ArchiveDestination, to item: Item, from reader: LibArchiveReader) throws(JobError) {
        guard paths.contains(original.relativePath) else { return note(item.destination, isWritten: false) }
        let isWritten = try tree.makeFile(
            item.destination, permissions: item.permissions, modified: item.modified
        ) { file throws(JobError) in
            try tree.read(original) { place, bytes throws(JobError) in
                if flag.isCancelled { throw .cancelled }
                try budget.willWrite(offset: place, count: Int64(bytes.count), consumed: reader.consumed)
                try tree.write(bytes, to: file)
            }
        }
        note(item.destination, isWritten: isWritten)
    }

    /// Nothing is read where libarchive can step over the data, and nothing where the header claims none: RAR5 gives up on
    /// the archive when a folder's data is asked for. An ISO gives its folders a size they have no data for, and a
    /// CPIO's link has its target as data, which libarchive read with the header.
    private func discard(_ entry: ArchiveEntry, from reader: LibArchiveReader) throws(JobError) {
        guard source.readsWhatItSkips, (entry.size ?? 0) > 0 else { return }
        let size = entry.kind == .folder || entry.kind == .symlink ? nil : entry.size
        try EntryData(reader: reader, flag: flag).copy(size: size, budget: &budget) { _ in }
    }

    private func item(_ destination: ArchiveDestination, _ header: LibArchiveReader.Header, _ entry: ArchiveEntry)
        -> Item
    {
        Item(
            destination: destination, permissions: permissions(destination, entry), modified: modified(header))
    }

    private func modified(_ header: LibArchiveReader.Header) -> timespec { header.modified ?? source.modified }

    /// The policy's; some tools store no bits at all, which would make a file nobody else can read.
    private func permissions(_ destination: ArchiveDestination, _ entry: ArchiveEntry) -> UInt16 {
        guard entry.mode & Self.permissionBits == 0 else { return destination.permissions }
        return destination.isFolder ? Self.folderPermissions : Self.filePermissions
    }
}
