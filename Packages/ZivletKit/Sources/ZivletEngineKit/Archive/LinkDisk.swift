import Darwin
import ZivletCore

/// Takes the way of each link on the disk itself and compares every step with `LinkTree`'s: the same link, the
/// same folder above, the same item, by device and inode. A disk may take a name for another item than any table of ours
/// says. Each step is a system call of its own that follows nothing, so a link that leads elsewhere is never used.
public struct LinkDisk {
    private struct FileID: Equatable {
        let device: dev_t
        let inode: ino_t
    }

    private let root: Int32
    private let tree: LinkTree
    private var folderIDs: [Int: FileID] = [:]

    /// `root`: the opened folder that `tree` is about. It must stay open, and nobody else may change what is in it.
    public init(_ root: Int32, _ tree: LinkTree) {
        self.root = root
        self.tree = tree
    }

    /// Whether the disk leads the link where the tree does. Whatever cannot be asked is a no.
    public mutating func agrees(on link: Int) -> Bool {
        guard leadsAsWritten(link, tree.path(ofLink: link), in: root) else { return false }
        let start = tree.folder(of: link)
        var folder = openat(root, start == LinkTree.root ? "." : tree.path(ofFolder: start), Self.opening)
        guard folder >= 0 else { return false }
        defer { close(folder) }
        var room = Int.max
        return tree.follow(link, room: &room) { stop in
            switch stop {
            case .up(let next): return move(&folder, to: "..", next)
            case .folder(let next, let name): return move(&folder, to: name, next)
            case .link(let next, let name):
                return Self.id(name, in: folder) == Self.id(tree.path(ofLink: next), in: root)
                    && leadsAsWritten(next, name, in: folder)
            case .file(let name, let around):
                guard let found = Self.id(name, in: folder) else { return false }
                return found == Self.id(tree.path(of: name, in: around), in: root)
            }
        }
    }

    private static let opening = O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC

    private mutating func move(_ folder: inout Int32, to name: String, _ next: Int) -> Bool {
        let opened = openat(folder, name, Self.opening)
        guard opened >= 0 else { return false }
        close(folder)
        folder = opened
        var info = stat()
        guard fstat(opened, &info) == 0, let expected = id(ofFolder: next) else { return false }
        return FileID(device: info.st_dev, inode: info.st_ino) == expected
    }

    private mutating func id(ofFolder folder: Int) -> FileID? {
        if let known = folderIDs[folder] { return known }
        let id = Self.id(folder == LinkTree.root ? "." : tree.path(ofFolder: folder), in: root)
        folderIDs[folder] = id
        return id
    }

    private func leadsAsWritten(_ link: Int, _ path: String, in folder: Int32) -> Bool {
        (try? StagedTree.target(of: path, in: folder)) == tree.target(of: link)
    }

    private static func id(_ path: String, in folder: Int32) -> FileID? {
        var info = stat()
        guard fstatat(folder, path, &info, AT_SYMLINK_NOFOLLOW_ANY) == 0 else { return nil }
        return FileID(device: info.st_dev, inode: info.st_ino)
    }
}
