import Darwin
import Foundation

/// The selected items without those that lie in another selected folder, which takes them along, and each only once.
/// Folders are told by device and inode on the way up from an item's real place, so neither links, case nor similar
/// names matter.
nonisolated enum MoveSelection {
    private struct FileID: Hashable {
        let device: dev_t
        let inode: ino_t
    }

    /// An item by the folder it is in and its own inode; the name tells two hard links apart.
    private struct Place: Hashable {
        let folder: FileID
        let item: FileID
        let name: String
    }

    static func outermost(_ items: [URL]) -> (kept: [URL], inside: [URL]) {
        let folders = Set(items.compactMap { id($0.path, S_IFDIR) })
        var seen: Set<Place> = []
        var kept: [URL] = []
        var inside: [URL] = []
        for item in items {
            guard let parent = realPath(item.deletingLastPathComponent().path) else {
                kept.append(item)
                continue
            }
            if !folders.isDisjoint(with: ancestors(parent)) {
                inside.append(item)
            } else if isNew(item, in: parent, &seen) {
                kept.append(item)
            }
        }
        return (kept, inside)
    }

    /// One that cannot be looked at is kept, for the move to say why.
    private static func isNew(_ item: URL, in parent: String, _ seen: inout Set<Place>) -> Bool {
        guard let folder = id(parent), let own = id(item.path) else { return true }
        return seen.insert(Place(folder: folder, item: own, name: MoveNames.key(item.lastPathComponent))).inserted
    }

    /// The folder itself and all those above it.
    private static func ancestors(_ folder: String) -> [FileID] {
        var found: [FileID] = []
        var path = folder
        while true {
            if let id = id(path) { found.append(id) }
            guard path != "/", !path.isEmpty else { return found }
            path = (path as NSString).deletingLastPathComponent
        }
    }

    private static func realPath(_ path: String) -> String? {
        guard let real = realpath(path, nil) else { return nil }
        defer { free(real) }
        return String(cString: real)
    }

    /// Of a link itself. Nil when nothing is there, or nothing of that kind.
    private static func id(_ path: String, _ kind: mode_t? = nil) -> FileID? {
        var info = stat()
        guard lstat(path, &info) == 0, kind == nil || info.st_mode & S_IFMT == kind else { return nil }
        return FileID(device: info.st_dev, inode: info.st_ino)
    }
}
