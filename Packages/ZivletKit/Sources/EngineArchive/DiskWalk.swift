import Darwin
import Foundation
import ZivletCore
import ZivletEngineKit

/// Lists one dropped file, or a folder with everything in it, without changing anything and without following a link
/// (`O_NOFOLLOW_ANY` below the item itself). Another volume mounted in the folder is listed and not entered. What cannot be read ends
/// the job: an archive that quietly lacks a file is worse than none.
final class DiskWalk {
    struct Item {
        /// Relative to the walk's root; empty for the root itself.
        let path: String
        /// The names from the root's own down, as the archive gets them.
        let names: [String]
        let info: stat
        let linkTarget: [UInt8]?
    }

    let info: stat
    private let root: Int32

    init(_ url: URL) throws(JobError) {
        // `O_NONBLOCK`: opening a pipe must not wait for its writer.
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw .unsupportedInput(errno == ELOOP ? .notAFile : .unreadable) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, [S_IFREG, S_IFDIR].contains(info.st_mode & S_IFMT) else {
            close(descriptor)
            throw .unsupportedInput(.notAFile)
        }
        root = descriptor
        self.info = info
    }

    deinit { close(root) }

    /// The same item, opened again: one descriptor per dropped item would be more than a process gets.
    convenience init(again url: URL, as first: stat) throws(JobError) {
        try self.init(url)
        guard info.st_ino == first.st_ino, info.st_dev == first.st_dev else { throw .unsupportedInput(.unreadable) }
    }

    var isFolder: Bool { info.st_mode & S_IFMT == S_IFDIR }

    /// Every item under the name `top`, each folder before what is in it; at most `limit`.
    func items(as top: String, limit: Int, flag: CancellationFlag) throws(JobError) -> [Item] {
        var found = [Item(path: "", names: [top], info: info, linkTarget: nil)]
        var pending = isFolder ? [found[0]] : []
        while let folder = pending.popLast() {
            if flag.isCancelled { throw .cancelled }
            let children = try children(of: folder)
            guard found.count + children.count <= limit else { throw .unsupportedInput(.tooManyEntries) }
            found += children
            pending += children.reversed().filter {
                $0.info.st_mode & S_IFMT == S_IFDIR && $0.info.st_dev == info.st_dev
            }
        }
        return found
    }

    private func children(of folder: Item) throws(JobError) -> [Item] {
        let directory = try descriptor(of: folder.path, O_DIRECTORY)
        defer { close(directory) }
        let names = Result { () throws(JobError) in try StagedFolder.entries(of: directory) }
        guard let names = try? names.get() else { throw .unsupportedInput(.unreadable) }
        var items: [Item] = []
        for name in names.sorted() where !ArchiveMemberNames.isLeftOut(name) {
            var info = stat()
            guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                throw .unsupportedInput(.unreadable)
            }
            items.append(
                Item(
                    path: folder.path.isEmpty ? name : folder.path + "/" + name,
                    names: folder.names + [ArchiveMemberNames.entryName(name)], info: info,
                    linkTarget: info.st_mode & S_IFMT == S_IFLNK ? try Self.target(name, in: directory) : nil))
        }
        return items
    }

    /// Opens an item for reading; the caller closes it.
    func descriptor(of path: String, _ flags: Int32 = 0) throws(JobError) -> Int32 {
        let descriptor =
            path.isEmpty
            ? openSelf(flags) : openat(root, path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC | flags)
        guard descriptor >= 0 else { throw .unsupportedInput(.unreadable) }
        return descriptor
    }

    /// A dropped file is read through the descriptor it was checked by.
    private func openSelf(_ flags: Int32) -> Int32 {
        isFolder ? openat(root, ".", O_RDONLY | O_CLOEXEC | flags) : fcntl(root, F_DUPFD_CLOEXEC, 0)
    }

    private static func target(_ name: String, in directory: Int32) throws(JobError) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: Int(PATH_MAX))
        let count = bytes.withUnsafeMutableBytes { buffer in
            readlinkat(directory, name, buffer.baseAddress?.assumingMemoryBound(to: CChar.self), buffer.count)
        }
        guard count >= 0 else { throw .unsupportedInput(.unreadable) }
        return Array(bytes.prefix(count))
    }
}
