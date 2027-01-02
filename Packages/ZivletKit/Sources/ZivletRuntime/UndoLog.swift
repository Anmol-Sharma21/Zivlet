import CryptoKit
import Darwin
import Foundation
import ZivletCore
import ZivletEngineKit

/// What identifies a file Zivlet wrote: inode, size and modification time, and for a folder of files what
/// it holds.
public struct FileStamp: Sendable, Equatable {
    public let fileID: UInt64
    public let byteCount: Int64
    public let modified: Date
    /// A digest of a folder's items; nil for a file.
    public let contents: String?

    public init(fileID: UInt64, byteCount: Int64, modified: Date, contents: String? = nil) {
        self.fileID = fileID
        self.byteCount = byteCount
        self.modified = modified
        self.contents = contents
    }

    /// The stamp of the item at `url` now, a link's own, or nil when nothing is there.
    public static func read(_ url: URL) -> FileStamp? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return FileStamp(
            fileID: UInt64(info.st_ino), byteCount: Int64(info.st_size), modified: date(info.st_mtimespec))
    }

    fileprivate static func date(_ time: timespec) -> Date {
        Date(timeIntervalSince1970: TimeInterval(time.tv_sec) + TimeInterval(time.tv_nsec) / 1e9)
    }

    /// The stamp of a published output: a file's own, or a folder's. Nil when nothing is there or it cannot
    /// be read.
    public static func readOutput(_ url: URL) -> FileStamp? { try? readPublished(url) }

    /// The same, with what stopped it.
    static func readPublished(_ url: URL) throws(JobError) -> FileStamp {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw .publishFailed(errno: errno) }
        if info.st_mode & S_IFMT == S_IFDIR { return try FolderStamp.read(url, fileID: UInt64(info.st_ino)) }
        return FileStamp(
            fileID: UInt64(info.st_ino), byteCount: Int64(info.st_size), modified: date(info.st_mtimespec))
    }
}

extension FileStamp {
    private static let unreadableByteCount: Int64 = -1

    var isUnreadable: Bool { byteCount == Self.unreadableByteCount }

    /// For Undo, where nil means that nothing is there: an output that is there but cannot be read gets a stamp that no
    /// published one has, so it is left alone.
    static func readForUndo(_ url: URL) -> FileStamp? {
        if let stamp = readOutput(url) { return stamp }
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return FileStamp(
            fileID: UInt64(info.st_ino), byteCount: unreadableByteCount, modified: date(info.st_mtimespec))
    }
}

/// The stamp of a folder: its inode, the sum of its items' sizes, their latest date, and a digest of each item's path,
/// kind, inode, size and date at any depth, so an item added, removed, renamed, edited or replaced changes it. Links are
/// not followed. The dates and sizes of folders are left out and so is `.DS_Store`: Finder writes one when someone only
/// looks at a folder.
private enum FolderStamp {
    static let finderFile = ".DS_Store"

    static func read(_ url: URL, fileID: UInt64) throws(JobError) -> FileStamp {
        let items = try items(in: url)
        var digest = SHA256()
        var byteCount: Int64 = 0
        var latest = timespec()
        for (path, found) in items {
            let info = found.st_mode & S_IFMT == S_IFDIR ? folderFacts(found) : found
            digest.update(data: line(path, info))
            byteCount += Int64(info.st_size)
            let date = info.st_mtimespec
            if (date.tv_sec, date.tv_nsec) > (latest.tv_sec, latest.tv_nsec) { latest = date }
        }
        return FileStamp(
            fileID: fileID, byteCount: byteCount, modified: FileStamp.date(latest),
            contents: digest.finalize().map { String(format: "%02x", $0) }.joined())
    }

    /// Every item but Finder's, sorted by path. Throws when one cannot be read: a stamp that left it out would not show a
    /// change to it, and Undo would put that change in the Trash.
    private static func items(in folder: URL) throws(JobError) -> [(path: String, info: stat)] {
        var items: [(path: String, info: stat)] = []
        try StagedTree.visit(folder) { path, name, info in
            if name != finderFile { items.append((path, info)) }
        }
        return items.sorted { $0.path < $1.path }
    }

    private static func folderFacts(_ info: stat) -> stat {
        var facts = stat()
        facts.st_mode = info.st_mode
        facts.st_ino = info.st_ino
        return facts
    }

    /// A name holds no NUL, so the line cannot be read two ways.
    private static func line(_ name: String, _ info: stat) -> Data {
        let time = info.st_mtimespec
        return Data(
            "\(name)\0\(info.st_mode & S_IFMT) \(info.st_ino) \(info.st_size) \(time.tv_sec).\(time.tv_nsec)\0".utf8)
    }
}

/// One output of an undoable batch, as it was published.
public struct UndoOutput: Sendable, Equatable, Codable {
    public let url: URL
    public let fileID: UInt64
    public let byteCount: Int64
    public let modified: Date
    /// A folder's digest; nil for a file, and in histories written before folders were published.
    public let contents: String?
    /// The drive it is on; nil when that has no UUID, and in older histories.
    public let volume: UUID?

    public init(_ output: PublishedOutput) { self.init(output, volume: nil) }

    init(_ output: PublishedOutput, volume: UUID?) {
        url = output.url
        fileID = output.fileID
        byteCount = output.byteCount
        modified = output.modified
        contents = output.contents
        self.volume = volume
    }

    var stamp: FileStamp {
        FileStamp(fileID: fileID, byteCount: byteCount, modified: modified, contents: contents)
    }
}

/// One undoable batch: the outputs a conversion published, the items a Move put elsewhere, or the copies
/// a Copy to… made (schema 2).
public struct UndoEntry: Sendable, Equatable, Codable {
    public enum Kind: Sendable, Equatable { case conversion, move, copy }

    public let batch: BatchID
    public let date: Date
    public let outputs: [UndoOutput]
    public let moves: [UndoMove]
    public let copies: [UndoCopy]

    public init(
        batch: BatchID, date: Date, outputs: [UndoOutput] = [], moves: [UndoMove] = [], copies: [UndoCopy] = []
    ) {
        self.batch = batch
        self.date = date
        self.outputs = outputs
        self.moves = moves
        self.copies = copies
    }

    public var kind: Kind {
        if !moves.isEmpty { return .move }
        return copies.isEmpty ? .conversion : .copy
    }

    var isEmpty: Bool { outputs.isEmpty && moves.isEmpty && copies.isEmpty }

    private enum CodingKeys: String, CodingKey { case batch, date, outputs, moves, copies }

    /// Histories written before moves existed have no `moves` key; schema 1 has no `copies` key.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            batch: try container.decode(BatchID.self, forKey: .batch),
            date: try container.decode(Date.self, forKey: .date),
            outputs: try container.decode([UndoOutput].self, forKey: .outputs),
            moves: try container.decodeIfPresent([UndoMove].self, forKey: .moves) ?? [],
            copies: try container.decodeIfPresent([UndoCopy].self, forKey: .copies) ?? [])
    }
}

/// The undo history, newest first: the last 20 batches, each kept for 24 hours. Immutable; every change
/// returns a new log. Written as schema 2 (copies); a schema 1 file, without the key, reads the same.
public struct UndoLog: Sendable, Equatable, Codable {
    public static let capacity = 20
    public static let lifetime: TimeInterval = 24 * 60 * 60
    public static let schema = 2

    public let entries: [UndoEntry]

    public init(entries: [UndoEntry] = []) { self.entries = entries }

    private enum CodingKeys: String, CodingKey { case schema, entries }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(entries: try container.decode([UndoEntry].self, forKey: .entries))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.schema, forKey: .schema)
        try container.encode(entries, forKey: .entries)
    }

    /// Adds `entry` as the newest; an entry without outputs or moves has nothing to undo and is not kept.
    public func recording(_ entry: UndoEntry, now: Date) -> UndoLog {
        guard !entry.isEmpty else { return pruned(now: now) }
        let others = entries.filter { $0.batch != entry.batch }
        return UndoLog(entries: Array(([entry] + others).prefix(Self.capacity))).pruned(now: now)
    }

    public func removing(_ batch: BatchID) -> UndoLog {
        UndoLog(entries: entries.filter { $0.batch != batch })
    }

    /// The batch's entry with only the outputs (or moved items) at `urls`, in place; removed when none are left.
    public func keeping(_ batch: BatchID, outputs urls: Set<URL>) -> UndoLog {
        UndoLog(
            entries: entries.compactMap { entry in
                guard entry.batch == batch else { return entry }
                let kept = UndoEntry(
                    batch: entry.batch, date: entry.date, outputs: entry.outputs.filter { urls.contains($0.url) },
                    moves: entry.moves.filter { urls.contains($0.moved) },
                    copies: entry.copies.filter { urls.contains($0.copy) })
                return kept.isEmpty ? nil : kept
            })
    }

    /// Drops entries older than `lifetime`.
    public func pruned(now: Date) -> UndoLog {
        UndoLog(entries: entries.filter { now.timeIntervalSince($0.date) <= Self.lifetime })
    }

    public func entry(for batch: BatchID) -> UndoEntry? { entries.first { $0.batch == batch } }
}

/// Why an output was left in place.
public enum UndoSkipReason: String, Sendable, Equatable, Codable {
    /// Edited, replaced or touched since Zivlet saved it.
    case changed
    /// No longer at its path.
    case missing
    /// The Trash refused it (permissions, volume without a Trash).
    case trashFailed
    /// A moved item's old place is taken by something else now.
    case originalTaken
    /// Moving an item back failed (its old folder is gone, permissions); Undo can try again.
    case moveFailed
    /// A moved item is back in its old place, and the other one could not be moved to the Trash.
    case copyLeft
    /// The same, because someone changed the other one while it was copied.
    case changedMeanwhile
    /// The Finder's Locked; Undo can try again.
    case locked
    /// Something in it cannot be read, so nobody knows whether it changed; Undo can try again.
    case unreadable
    /// Its drive isn't connected; Undo can try again.
    case driveAway
}

public struct UndoSkip: Sendable, Equatable {
    public let url: URL
    public let reason: UndoSkipReason

    public init(url: URL, reason: UndoSkipReason) {
        self.url = url
        self.reason = reason
    }
}

/// What an undo will do: outputs still exactly as published go to the Trash; every other one is listed.
public struct UndoPlan: Sendable, Equatable {
    public let trash: [URL]
    public let skipped: [UndoSkip]
}

public enum UndoPlanner {
    /// Pure: `stamp` reads the file as it is now (nil = missing).
    public static func plan(
        _ entry: UndoEntry, stamp: (URL) -> FileStamp?, isAway: (URL, UUID?) -> Bool = { _, _ in false }
    ) -> UndoPlan {
        var trash: [URL] = []
        var skipped: [UndoSkip] = []
        for output in entry.outputs {
            switch stamp(output.url) {
            case .none:
                let reason: UndoSkipReason = isAway(output.url, output.volume) ? .driveAway : .missing
                skipped.append(UndoSkip(url: output.url, reason: reason))
            case .some(let current) where current == output.stamp: trash.append(output.url)
            case .some(let current):
                skipped.append(UndoSkip(url: output.url, reason: current.isUnreadable ? .unreadable : .changed))
            }
        }
        return UndoPlan(trash: trash, skipped: skipped)
    }
}
