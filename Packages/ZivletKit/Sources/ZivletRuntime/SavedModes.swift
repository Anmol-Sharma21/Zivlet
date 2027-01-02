import Darwin
import Foundation
import ZivletEngineKit
import os

/// The permissions of a moved item and of everything in it, for the way back from a FAT or exFAT drive, which keeps
/// none, and the folders in it that are Locked, which it only keeps for files. What came in there meanwhile gets the usual ones of the item.
public struct SavedModes: Sendable, Equatable, Codable {
    private static let bits: mode_t = 0o777
    private static let link: UInt16 = 0o755
    /// For the undo history's size. A file beyond it gets the usual ones too.
    private static let mostOthers = 10_000

    let file: UInt16
    let folder: UInt16
    /// By path in the item, "" for the item itself; only those that differ from the two.
    let others: [String: UInt16]
    /// The flags of the Locked folders by path; nil in older histories.
    let locks: [String: UInt32]?

    /// Nil when nothing can be read.
    public static func read(_ item: URL) -> SavedModes? {
        guard let all = all(in: item) else { return nil }
        let file = usual(all.filter { $0.kind == S_IFREG }) ?? 0o644
        let folder = usual(all.filter { $0.kind == S_IFDIR }) ?? 0o755
        let none = SavedModes(file: file, folder: folder, others: [:], locks: nil)
        let others = all.filter { $0.mode != none.mode(of: $0) }.prefix(mostOthers)
        return SavedModes(
            file: file, folder: folder, others: Dictionary(others.map { ($0.path, $0.mode) }) { first, _ in first },
            locks: Dictionary(
                all.filter { $0.kind == S_IFDIR && $0.lock != 0 }.map { ($0.path, $0.lock) }
            ) { first, _ in first })
    }

    /// Whether the drive that `folder` is on keeps none.
    public static func areNeeded(in folder: URL) -> Bool {
        let opened = open(folder.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard opened >= 0 else { return false }
        defer { close(opened) }
        return StoredName.decomposes(opened)
    }

    /// Gives a copy that nobody else has yet its permissions back, each folder after what is in it.
    func apply(to copy: URL) {
        for item in (Self.all(in: copy) ?? []).reversed() {
            let mode = mode(of: item)
            let path = item.path.isEmpty ? copy.path : copy.path + "/" + item.path
            if mode != item.mode, lchmod(path, mode_t(mode) & Self.bits) != 0 {
                HiddenCopy.logger.error("Undo: permissions not set: \(errno, privacy: .public)")
            }
            // Last, and after what is in it: nothing in a Locked folder can be changed.
            if let lock = locks?[item.path], item.kind == S_IFDIR, lchflags(path, item.lock | lock) != 0 {
                HiddenCopy.logger.error("Undo: a folder is not locked again: \(errno, privacy: .public)")
            }
        }
    }

    private struct Item {
        let path: String
        let kind: mode_t
        let mode: UInt16
        let lock: UInt32
    }

    private func mode(of item: Item) -> UInt16 {
        if let own = others[item.path] { return own }
        return switch item.kind {
        case S_IFDIR: folder
        case S_IFLNK: Self.link
        default: file
        }
    }

    private static func all(in url: URL) -> [Item]? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        var items = [item("", info)]
        if info.st_mode & S_IFMT == S_IFDIR {
            guard (try? StagedTree.visit(url, { path, _, info in items.append(item(path, info)) })) != nil else {
                return nil
            }
        }
        return items
    }

    private static func item(_ path: String, _ info: stat) -> Item {
        Item(
            path: path, kind: info.st_mode & S_IFMT, mode: UInt16(info.st_mode & bits),
            lock: info.st_flags & UInt32(UF_IMMUTABLE | UF_APPEND))
    }

    private static func usual(_ items: [Item]) -> UInt16? {
        Dictionary(grouping: items, by: \.mode).max { ($0.value.count, $0.key) < ($1.value.count, $1.key) }?.key
    }
}
