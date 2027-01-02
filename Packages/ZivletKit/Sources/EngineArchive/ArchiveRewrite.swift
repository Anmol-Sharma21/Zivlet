import Darwin
import Foundation
import ZivletCore
import ZivletEngineKit

/// Writes one archive's entries into another, one by one, with no temporary files. Every name goes through
/// `ArchiveEntryPolicy` and every byte through `ArchiveBudget`; what the policy refuses is left out and counted. Owners,
/// extended attributes, flags and special permission bits are not carried over. One value does one attempt.
final class ArchiveRewrite {
    private static let permissionBits: UInt16 = 0o777
    private static let filePermissions: UInt16 = 0o644
    private static let folderPermissions: UInt16 = 0o755

    /// What one attempt is told about locked files.
    struct Locks {
        /// Opens the source.
        var password: JobSecret?
        /// Leaves out what the password does not open, instead of giving up.
        var leavesOthersOut = false
        /// Entries an earlier attempt found out about too late, by their place in the archive.
        var excluded: Set<Int> = []
        /// One of these took the password, though its data came out wrong.
        var hasSeemedToOpen = false
    }

    private let source: ArchiveSource
    private let locks: Locks
    private let writer: LibArchiveWriter
    private let isZip: Bool
    private let flag: CancellationFlag
    private let progress: ProgressSink

    private var budget: ArchiveBudget
    private var policy = ArchiveEntryPolicy(root: URL(filePath: "/"))
    private var copies = HardlinkCopies()
    private var folders: Set<String> = []
    private var writtenCount = 0
    private var written: [ArchiveDestination] = []
    /// The links, which come last: only then is known what they can lead to.
    private var links: [(entry: ArchiveEntry, modified: timespec)] = []
    private var openedCount = 0
    private var otherPasswords = 0
    /// The current entry's header is written: it can no longer be left out.
    private var hasBegun = false
    /// The entry whose password turned out to be another one after its header was written, or in a way that ended the
    /// reader: another attempt can do without it.
    private(set) var refusedEntry: Int?
    /// A file with the old encryption took the password, though its data came out wrong.
    private(set) var hasSeemedToOpen = false
    /// What earlier passes read of the archive.
    private var consumedBefore: Int64 = 0

    init(
        _ source: ArchiveSource, _ locks: Locks, writer: LibArchiveWriter, kind: LibArchiveWriter.Kind,
        flag: CancellationFlag, progress: ProgressSink
    ) throws(JobError) {
        self.source = source
        self.locks = locks
        self.writer = writer
        isZip = kind == .zip
        self.flag = flag
        self.progress = progress
        budget = ArchiveBudget(archiveBytes: try source.open(flag: flag).byteCount, freeBytes: nil)
    }

    /// Writes everything and says what was left out. The caller finishes the writer.
    func run() throws(JobError) -> SkippedItems {
        let oneFileSize = source.set.isOneFile ? try measureOneFile() : nil
        let reader = try source.open(locks.password, flag: flag)
        var index = 0
        while let header = try reader.next() {
            if flag.isCancelled { throw .cancelled }
            try budget.beginEntry(packedSize: nil, isMetadata: header.entry.isMacMetadata)
            try rewrite(header, index, oneFileSize: oneFileSize, from: reader)
            index += 1
            progress.report(Self.fraction(reader))
        }
        consumedBefore += reader.consumed
        try writeCopies()
        try writeLinks()
        // Opening some of it is what was asked for; opening none of it means the password is wrong, or may be.
        if otherPasswords > 0, openedCount == 0 {
            throw hasSeemedToOpen || locks.hasSeemedToOpen
                ? .unsupportedInput(.damagedOrOtherPassword) : .wrongPassword
        }
        let skipped = policy.skipped.adding(.link, count: copies.count).adding(.otherPassword, count: otherPasswords)
        guard writtenCount > 0 else {
            throw skipped.isEmpty ? .unsupportedInput(.archiveDamaged) : .nothingToExtract(skipped)
        }
        return skipped.adding(reader.findings)
    }

    private static func fraction(_ reader: LibArchiveReader) -> Double {
        reader.byteCount > 0 ? min(1, Double(reader.consumed) / Double(reader.byteCount)) : 1
    }

    /// A tar needs a file's size before its data, and one compressed file says nowhere how long it is.
    private func measureOneFile() throws(JobError) -> Int64 {
        let reader = try source.open(flag: flag)
        var trial = budget
        guard try reader.next() != nil else { return 0 }
        try trial.beginEntry(packedSize: nil)
        return try EntryData(reader: reader, flag: flag)
            .copy(size: nil, budget: &trial) { _ in }
    }
}

// MARK: - Entries

extension ArchiveRewrite {
    private func rewrite(
        _ header: LibArchiveReader.Header, _ index: Int, oneFileSize: Int64?, from reader: LibArchiveReader
    ) throws(JobError) {
        let entry = source.entry(header)
        // An extraction can say that it left a file out; an archive that replaces this one must not be made without it.
        guard !entry.path.isEmpty else { throw .unsupportedInput(.unreadableName) }
        let size = oneFileSize ?? entry.size ?? 0
        guard size >= 0 else { throw .unsupportedInput(.archiveDamaged) }
        let modified = header.modified ?? source.modified
        switch try policy.decide(entry) {
        case .write(let destination) where destination.isFolder:
            try discard(header, size, from: reader)
            guard folders.insert(destination.relativePath).inserted else { return }
            try writeEmpty(.folder, at: destination, entry, modified)
        case .write(let destination):
            let isWritten = try leavingOthersOut(header, index, from: reader) { () throws(JobError) in
                try writeFile(header, size, to: destination, permissions(entry), modified, from: reader)
            }
            if isWritten { copies.wrote(destination, entry: index) }
        case .link:
            links.append((entry, modified))
            try discard(header, size, from: reader)
        case .copy(let file, let destination):
            try writeHardlink(header, size, index, of: file, to: destination, modified, from: reader)
        case .skip:
            try discard(header, size, from: reader)
        }
    }

    /// Writes a file, or counts it when the password does not open it and it may be left out. False: it was not written.
    private func leavingOthersOut(
        _ header: LibArchiveReader.Header, _ index: Int, from reader: LibArchiveReader,
        _ write: () throws(JobError) -> Void
    ) throws(JobError) -> Bool {
        guard !locks.excluded.contains(index) else {
            otherPasswords += 1
            return false
        }
        hasBegun = false
        do throws(JobError) {
            try write()
            if header.entry.isEncrypted { openedCount += 1 }
            return true
        } catch {
            guard header.entry.isEncrypted, error == .wrongPassword else { throw error }
            hasSeemedToOpen = hasSeemedToOpen || reader.hasSeemedToOpen
            guard locks.leavesOthersOut else {
                // The password is right for a file before this one, so asking for it again would not help.
                throw openedCount > 0 || hasSeemedToOpen ? .unsupportedInput(.damagedOrOtherPassword) : error
            }
            guard !hasBegun, !reader.isDead else {
                refusedEntry = index
                throw error
            }
            otherPasswords += 1
            return false
        }
    }

    private func writeEmpty(
        _ content: LibArchiveWriter.Item.Content, at destination: ArchiveDestination, _ entry: ArchiveEntry,
        _ modified: timespec
    ) throws(JobError) {
        try writer.begin(
            .init(
                path: destination.relativePath, content: content,
                permissions: permissions(entry, isFolder: destination.isFolder), modified: modified))
        try writer.endEntry()
        written.append(destination)
        writtenCount += 1
    }

    /// cpio, and some tar files, put the contents on the link's own entry; then it is a file like any other.
    private func writeHardlink(
        _ header: LibArchiveReader.Header, _ size: Int64, _ index: Int, of file: ArchiveDestination,
        to destination: ArchiveDestination, _ modified: timespec, from reader: LibArchiveReader
    ) throws(JobError) {
        if size > 0 {
            try writeFile(header, size, to: destination, permissions(header.entry), modified, from: reader)
            return copies.wrote(destination, entry: index)
        }
        guard isZip else {
            return try writeEmpty(.hardlink(file.relativePath), at: destination, header.entry, modified)
        }
        let copy = HardlinkCopies.Copy(
            destination: destination, permissions: permissions(header.entry), modified: modified)
        guard copies.add(copy, of: file) else { throw .internalInvariant("A hardlink to a file nobody wrote.") }
    }

    /// The first part of the data is held until it is known whether the file goes in packed.
    private func writeFile(
        _ header: LibArchiveReader.Header, _ size: Int64, to destination: ArchiveDestination, _ permissions: UInt16,
        _ modified: timespec, from reader: LibArchiveReader
    ) throws(JobError) {
        var held: Data? = Data()
        func start(_ sample: Data) throws(JobError) {
            try begin(destination, size, permissions, modified, sample: sample)
            held = nil
        }
        try data(of: reader).copy(size: size, budget: &budget) { bytes throws(JobError) in
            guard var sample = held else { return try writer.write(bytes) }
            sample.append(contentsOf: bytes)
            held = sample
            if sample.count >= StoreHeuristic.sampleBytes { try start(sample) }
        }
        if let sample = held { try start(sample) }
        try writer.endEntry()
        writtenCount += 1
    }

    /// Begins a file and writes what was held of it.
    private func begin(
        _ destination: ArchiveDestination, _ size: Int64, _ permissions: UInt16, _ modified: timespec, sample: Data
    ) throws(JobError) {
        hasBegun = true
        written.append(destination)
        let name = destination.parts.last ?? destination.relativePath
        let isStored = isZip && StoreHeuristic.shouldStore(name: name, sample: sample)
        try writer.begin(
            .init(
                path: destination.relativePath, content: .file(size: size, isStored: isStored),
                permissions: permissions, modified: modified))
        try write(sample)
    }

    private func writeLinks() throws(JobError) {
        for link in try policy.finishLinks(among: written) {
            let (entry, modified) = links[link.number]
            try writeEmpty(.symlink(link.target), at: link.destination, entry, modified)
        }
    }

    private func write(_ data: Data) throws(JobError) {
        // Typed throws do not pass through `withUnsafeBytes`.
        try data.withUnsafeBytes { bytes in Result { () throws(JobError) in try writer.write(bytes) } }.get()
    }

    /// Gets past the data of an entry that is not written. Nothing is read where libarchive can step over it, and
    /// nothing where the header claims none: RAR5 gives up on the archive when a folder's data is asked for.
    private func discard(_ header: LibArchiveReader.Header, _ size: Int64, from reader: LibArchiveReader)
        throws(JobError)
    {
        guard source.readsWhatItSkips, size > 0 else { return }
        try data(of: reader).copy(size: size, budget: &budget) { _ in }
    }

    private func data(of reader: LibArchiveReader) -> EntryData {
        EntryData(reader: reader, consumedBefore: consumedBefore, flag: flag)
    }

    /// The stored bits without setuid, setgid and sticky; some tools store none at all.
    private func permissions(_ entry: ArchiveEntry, isFolder: Bool = false) -> UInt16 {
        let bits = entry.mode & Self.permissionBits
        guard bits == 0 else { return bits }
        return isFolder ? Self.folderPermissions : Self.filePermissions
    }
}

// MARK: - Hardlinks into a ZIP

extension ArchiveRewrite {
    private func writeCopies() throws(JobError) {
        var passes = 0
        while !copies.isEmpty, passes < HardlinkCopies.maxPasses {
            passes += 1
            let reader = try source.open(locks.password, flag: flag)
            var index = 0
            while !copies.isEmpty, let header = try reader.next() {
                if flag.isCancelled { throw .cancelled }
                try writeCopies(of: header, index, from: reader)
                index += 1
            }
            consumedBefore += reader.consumed
        }
    }

    private func writeCopies(of header: LibArchiveReader.Header, _ index: Int, from reader: LibArchiveReader)
        throws(JobError)
    {
        let size = header.entry.size ?? 0
        let taken = copies.take(index, size: size)
        guard let first = taken.first else { return }
        guard taken.count > 1 else {
            try budget.beginEntry(packedSize: nil)
            return try writeFile(
                header, size, to: first.destination, first.permissions, first.modified, from: reader)
        }
        var held = Data()
        for (number, copy) in taken.enumerated() {
            try budget.beginEntry(packedSize: nil)
            if number == 0 {
                try data(of: reader).copy(size: size, budget: &budget) {
                    held.append(contentsOf: $0)
                }
            } else {
                try budget.willWrite(offset: 0, count: size, consumed: consumedBefore + reader.consumed)
            }
            try begin(copy.destination, size, copy.permissions, copy.modified, sample: held)
            try writer.endEntry()
            writtenCount += 1
        }
    }
}
