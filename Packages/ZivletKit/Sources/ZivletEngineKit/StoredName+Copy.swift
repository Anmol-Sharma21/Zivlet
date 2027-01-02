import Darwin
import Foundation
import ZivletCore

extension StoredName {
    /// Gives what was copied from `original` the names it has there, in the form that other tools can handle on the copy's
    /// drive; between drives that take every form nothing happens. `copyfile` names the items in a folder as the
    /// original's drive lists them, so that is walked: FAT does not find every one of them by the name it lists.
    public static func settle(_ copy: URL, like original: URL) throws(JobError) {
        let root = open(copy.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard root >= 0 else { return }  // A file: its one name is its place's.
        defer { close(root) }
        let source = open(original.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard source >= 0 else { throw StagedFolder.failure(errno) }
        defer { close(source) }
        guard decomposes(root) || decomposes(source) else { return }
        var pending = [(there: [String](), here: [String]())]
        while let folder = pending.popLast() {
            let there = try opened(folder.there, in: source)
            defer { close(there) }
            let here = try opened(folder.here, in: root)
            defer { close(here) }
            for name in try StagedFolder.entries(of: there) {
                let settled = form(written(name, in: there), in: here)
                if !settled.utf8.elementsEqual(name.utf8) { try respell(name, as: settled, in: here) }
                var info = stat()
                guard fstatat(there, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw StagedFolder.failure(errno) }
                guard info.st_mode & S_IFMT == S_IFDIR else { continue }
                pending.append((folder.there + [name], folder.here + [settled]))
            }
        }
    }

    /// One folder at a time: decomposed, a path can be longer than macOS takes in one call, and the copy's is longer than
    /// the original's.
    private static func opened(_ path: [String], in root: Int32) throws(JobError) -> Int32 {
        var folder = root
        for name in ["."] + path {
            let next = openat(folder, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            let code = errno
            if folder != root { close(folder) }
            guard next >= 0 else { throw StagedFolder.failure(code) }
            folder = next
        }
        return folder
    }

    /// By way of another name: to the drive both forms are one file. A name that was not copied is none to settle.
    private static func respell(_ name: String, as settled: String, in folder: Int32) throws(JobError) {
        let item = openat(folder, name, O_EVTONLY | O_SYMLINK | O_NONBLOCK | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard item >= 0 else {
            if errno == ENOENT { return }
            throw StagedFolder.failure(errno)
        }
        defer { close(item) }
        try unlocked([folder, item]) { () throws(JobError) in
            let between = UUID().uuidString
            for (from, to) in [(name, between), (between, settled)] {
                if let code = rename(from, in: folder, to: to, in: folder) { throw .publishFailed(errno: code) }
            }
        }
    }

    private static let locks = UInt32(UF_IMMUTABLE | UF_APPEND)

    /// Runs `body` with the opened items unlocked, and then locks them again. `copyfile` brings the Finder's Locked along,
    /// and neither a locked item nor one in a locked folder can be renamed.
    private static func unlocked(_ items: [Int32], _ body: () throws(JobError) -> Void) throws(JobError) {
        var locked: [(item: Int32, flags: UInt32)] = []
        for item in items {
            var info = stat()
            guard fstat(item, &info) == 0 else { throw StagedFolder.failure(errno) }
            if info.st_flags & locks != 0 { locked.append((item, info.st_flags)) }
        }
        for entry in locked { try setFlags(entry.flags & ~locks, of: entry.item) }
        let done = Result { () throws(JobError) in try body() }
        for entry in locked { try setFlags(entry.flags, of: entry.item) }
        try done.get()
    }

    private static func setFlags(_ flags: UInt32, of item: Int32) throws(JobError) {
        guard fchflags(item, flags) == 0 else { throw StagedFolder.failure(errno) }
    }
}
