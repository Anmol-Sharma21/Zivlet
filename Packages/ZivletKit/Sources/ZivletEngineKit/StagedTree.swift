import Darwin
import Foundation
import ZivletCore

/// The staged folder of a job that writes folders too: an extraction. It is `StagedFolder`'s folder, checked
/// and removed at every depth. Everything is reached from the opened folder and through no symbolic link,
/// wherever in the path one is (`O_NOFOLLOW_ANY`), and one folder is open at a time, so depth costs no descriptors.
public enum StagedTree {
    public struct Item: Sendable, Equatable {
        /// Relative to the tree's folder.
        public let path: String
        public let isFolder: Bool

        /// Split by bytes: "/" and a combining mark after it are one Swift `Character`.
        var names: [String] { path.utf8.split(separator: UInt8(ascii: "/")).map { String(Substring($0)) } }

        public init(path: String, isFolder: Bool) {
            self.path = path
            self.isFolder = isFolder
        }
    }

    /// What a checked tree holds, sorted by path (so a folder comes before what is in it), and the sum of the files'
    /// sizes.
    public struct Contents: Sendable, Equatable {
        public let items: [Item]
        public let byteCount: Int64

        public init(items: [Item], byteCount: Int64) {
            self.items = items
            self.byteCount = byteCount
        }
    }

    /// The folder must be a private one of this user and hold, at any depth, only folders, regular files of this user with
    /// one link, and symbolic links that lead to one of these (`LinkTree`), also on the disk itself (`LinkDisk`); at most `limit` of them.
    /// `top`: the one item
    /// that is published, which every link must stay in. macOS's own `._<item>` files beside their items, on a volume without
    /// extended attributes, are checked too but are not items. `isHeld`: the folder has its published mode already and is
    /// in a private one of the app's. `isCancelled` is asked before each link is looked for on the disk.
    @discardableResult
    public static func check(
        _ folder: URL, limit: Int = ArchiveLimits.maxEntries, isHeld: Bool = false, publishing top: String? = nil,
        isCancelled: () -> Bool = { false }
    ) throws(JobError) -> Contents {
        let root = try StagedFolder.open(folder)
        defer { close(root) }
        if !isHeld, try !StagedFolder.isPrivate(root) { throw StagedFolder.replaced }
        var items: [Item] = []
        var links: [(path: String, target: [UInt8])] = []
        var given = GivenNames()
        var byteCount: Int64 = 0
        try walk(root) { (entry: Entry) throws(JobError) in
            let isFile = entry.info.st_mode & S_IFMT == S_IFREG && entry.info.st_nlink == 1
            guard isFile || entry.isFolder || entry.isLink, entry.info.st_uid == geteuid() else {
                throw StagedFolder.replaced
            }
            if entry.isCompanion, isFile { return }
            guard items.count < limit else { throw .unsupportedInput(.tooManyEntries) }
            items.append(Item(path: entry.path, isFolder: entry.isFolder))
            given.add(entry)
            if isFile { byteCount += Int64(entry.info.st_size) }
            if entry.isLink { links.append((entry.path, try target(of: entry.name, in: entry.parent))) }
        }
        if !links.isEmpty { try check(links, among: items, given, publishing: top, in: root, isCancelled) }
        return Contents(items: items.sorted { $0.path < $1.path }, byteCount: byteCount)
    }

    private static func check(
        _ links: [(path: String, target: [UInt8])], among items: [Item], _ given: GivenNames,
        publishing top: String?, in root: Int32, _ isCancelled: () -> Bool
    ) throws(JobError) {
        var tree = LinkTree()
        let paths = Set(links.map(\.path))
        // Two items with one name for a Mac, on a disk that tells them apart, would make the answer a guess.
        for item in items where !paths.contains(item.path) {
            guard tree.add(given.names(of: item.path), isFolder: item.isFolder) else { throw StagedFolder.replaced }
        }
        for link in links {
            guard tree.addLink(given.names(of: link.path), to: link.target) else {
                throw StagedFolder.replaced
            }
        }
        guard tree.linksInside(top).count == links.count else { throw StagedFolder.replaced }
        var disk = LinkDisk(root, tree)
        for link in links.indices {
            if isCancelled() { throw .cancelled }
            guard disk.agrees(on: link) else { throw StagedFolder.replaced }
        }
    }

    /// The names that the items were given, which links go by: FAT and exFAT list some in another order of marks
    /// (`StoredName.written`), and that is another name.
    private struct GivenNames {
        /// By the listed path; only those of which a part differs.
        private var others: [String: [String]] = [:]

        mutating func add(_ entry: Entry) {
            let folder = Array(Item(path: entry.path, isFolder: false).names.dropLast())
            let name = StoredName.written(entry.name, in: entry.parent)
            let around = folder.isEmpty ? nil : others[folder.joined(separator: "/")]
            guard around != nil || !name.utf8.elementsEqual(entry.name.utf8) else { return }
            others[entry.path] = (around ?? folder) + [name]
        }

        func names(of path: String) -> [String] { others[path] ?? Item(path: path, isFolder: false).names }
    }

    /// Where the link `name` of an opened folder leads, as it is written. Empty when it is no link (any more).
    public static func target(of name: String, in folder: Int32) throws(JobError) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: Int(PATH_MAX))
        let count = bytes.withUnsafeMutableBytes {
            readlinkat(folder, name, $0.baseAddress?.assumingMemoryBound(to: CChar.self), $0.count)
        }
        if count < 0, errno == EINVAL { return [] }
        guard count >= 0 else { throw StagedFolder.failure(errno) }
        // One that fills the room may be longer.
        guard count < bytes.count else { throw StagedFolder.replaced }
        return Array(bytes[..<count])
    }

    /// Removes the entry `name` of an opened folder with everything in it; a link in any place is removed as a link.
    /// Already gone is fine.
    static func remove(named name: String, in directory: Int32) throws(JobError) {
        let root = try openFolder(name, in: directory)
        defer { close(root) }
        var folders: [String] = []
        // On FAT, removing an item takes its `._` file along.
        try walk(root, skipsGone: true) { (entry: Entry) throws(JobError) in
            if entry.isFolder { folders.append(entry.path) } else { try unlink(entry.name, in: entry.parent) }
        }
        // A folder is met before the ones inside it.
        for folder in folders.reversed() { try unlink(folder, in: root, flags: AT_REMOVEDIR) }
        try unlink(name, in: directory, flags: AT_REMOVEDIR)
    }

    /// Removes a copy that Zivlet made of some item, with the flags and modes that came along. A file with another hard
    /// link keeps both there. What cannot be removed stays where it was in the copy, and nothing on another volume is
    /// touched. Already gone is fine.
    public static func removeCopy(_ copy: URL) throws(JobError) {
        var info = stat()
        guard lstat(copy.path, &info) == 0 else {
            if errno == ENOENT { return }
            throw StagedFolder.failure(errno)
        }
        guard info.st_mode & S_IFMT == S_IFDIR else { return try unlinkLocked(copy.path, info, in: AT_FDCWD) }
        try unlockFolder(copy.path, info, in: AT_FDCWD)
        let root = try openFolder(copy.path, in: AT_FDCWD, flags: O_NOFOLLOW)
        defer { close(root) }
        var folders: [String] = []
        try walk(root, skipsGone: true) { (entry: Entry) throws(JobError) in
            guard entry.isFolder else { return try unlinkLocked(entry.name, entry.info, in: entry.parent) }
            try unlockFolder(entry.name, entry.info, in: entry.parent)
            folders.append(entry.path)
        }
        for folder in folders.reversed() { try unlink(folder, in: root, flags: AT_REMOVEDIR) }
        let code = StoredName.unlink(copy.path, in: AT_FDCWD, flags: AT_REMOVEDIR)
        guard code == 0 || code == ENOENT else { throw StagedFolder.failure(code) }
    }

    private static let locks = UInt32(UF_IMMUTABLE | UF_APPEND)

    /// By name: a folder that nobody may read cannot be opened.
    private static func setFlags(_ flags: UInt32, _ name: String, in parent: Int32) throws(JobError) {
        var wanted = attrlist()
        wanted.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        wanted.commonattr = attrgroup_t(ATTR_CMN_FLAGS)
        var value = flags
        let size = MemoryLayout<UInt32>.size
        guard setattrlistat(parent, name, &wanted, &value, size, UInt32(FSOPT_NOFOLLOW)) == 0 else {
            throw StagedFolder.failure(errno)
        }
    }

    private static func unlockFolder(_ name: String, _ info: stat, in parent: Int32) throws(JobError) {
        if info.st_flags & locks != 0 { try setFlags(info.st_flags & ~locks, name, in: parent) }
        guard info.st_mode & S_IRWXU != S_IRWXU else { return }
        let mode = info.st_mode & ~S_IFMT | S_IRWXU
        guard fchmodat(parent, name, mode, AT_SYMLINK_NOFOLLOW) == 0 else { throw StagedFolder.failure(errno) }
    }

    private static func unlinkLocked(_ name: String, _ info: stat, in folder: Int32) throws(JobError) {
        guard info.st_flags & locks != 0 else { return try unlinkEntry(name, in: folder) }
        var other: Int32?
        if info.st_nlink > 1 {
            let file = openat(folder, name, O_EVTONLY | O_SYMLINK | O_NONBLOCK | O_CLOEXEC)
            guard file >= 0 else { throw StagedFolder.failure(errno) }
            other = file
        }
        // Its other hard link is somewhere else, and was locked too.
        defer {
            if let other {
                _ = fchflags(other, info.st_flags)
                close(other)
            }
        }
        try setFlags(info.st_flags & ~locks, name, in: folder)
        try unlinkEntry(name, in: folder)
    }

    /// The name of a copy itself may be a path with links above it, as the person's folder has them.
    private static func unlinkEntry(_ name: String, in folder: Int32) throws(JobError) {
        let code = StoredName.unlink(name, in: folder)
        guard code == 0 || code == ENOENT else { throw StagedFolder.failure(code) }
    }

    /// Takes a published tree back: only the items it was published with, so what someone else put there meanwhile
    /// stays, with the folders around it.
    public static func remove(_ folder: URL, only contents: Contents) throws(JobError) {
        let root = try openFolder(folder.path, in: AT_FDCWD, flags: O_NOFOLLOW)
        defer { close(root) }
        try StagedFolder.checkNoMount(root)
        let ownVolume = try volume(of: root)
        for item in contents.items.reversed() {
            var info = stat()
            guard fstatat(root, item.path, &info, AT_SYMLINK_NOFOLLOW_ANY) == 0 else {
                if errno == ENOENT { continue }
                throw StagedFolder.failure(errno)
            }
            // On a volume someone mounted in there, nothing is this tree's.
            guard info.st_dev == ownVolume else { continue }
            do {
                try unlink(item.path, in: root, flags: item.isFolder ? AT_REMOVEDIR : 0)
            } catch .publishFailed(errno: ENOTEMPTY) {
                continue
            }
        }
        let code = StoredName.unlink(folder.path, in: AT_FDCWD, flags: AT_REMOVEDIR)
        guard [0, ENOENT, ENOTEMPTY].contains(code) else { throw StagedFolder.failure(code) }
    }

    /// Every entry below a published folder, each folder before what is in it, with its path in it, its name and what
    /// `lstat` says, but for macOS's own `._<item>` files: those change without anyone changing the item. Throws when one
    /// cannot be read, or when another volume is mounted in there.
    public static func visit(_ folder: URL, _ body: (_ path: String, _ name: String, _ info: stat) -> Void)
        throws(JobError)
    {
        let root = try openFolder(folder.path, in: AT_FDCWD, flags: O_NOFOLLOW)
        defer { close(root) }
        try walk(root) { (entry: Entry) throws(JobError) in
            if entry.isCompanion, !entry.isFolder { return }
            body(entry.path, entry.name, entry.info)
        }
    }

    private struct Entry {
        let path: String
        let name: String
        let info: stat
        /// The opened folder the entry is in; open only while it is visited.
        let parent: Int32
        let isCompanion: Bool

        var isFolder: Bool { info.st_mode & S_IFMT == S_IFDIR }
        var isLink: Bool { info.st_mode & S_IFMT == S_IFLNK }
    }

    /// Visits everything below the opened folder, each folder before what is in it. An entry that is listed but not
    /// found is an error, unless the visit itself removes entries: a damaged FAT or HFS+ volume lists names that are not
    /// valid text and cannot be looked up again, and leaving one out would hide a file from Undo.
    private static func walk(
        _ root: Int32, skipsGone: Bool = false, _ visit: (Entry) throws(JobError) -> Void
    ) throws(JobError) {
        try StagedFolder.checkNoMount(root)
        let ownVolume = try volume(of: root)
        var pending = [""]
        while let folder = pending.popLast() {
            let directory = try openFolder(folder.isEmpty ? "." : folder, in: root)
            defer { close(directory) }
            // Another volume mounted in the tree is not the job's.
            guard try volume(of: directory) == ownVolume else { throw StagedFolder.replaced }
            let names = try StagedFolder.entries(of: directory)
            let companions = try StagedFolder.companions(among: names, in: directory)
            for name in names {
                var info = stat()
                guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                    if skipsGone, errno == ENOENT { continue }
                    throw StagedFolder.failure(errno)
                }
                let entry = Entry(
                    path: folder.isEmpty ? name : folder + "/" + name, name: name, info: info, parent: directory,
                    isCompanion: companions.contains(name))
                try visit(entry)
                if entry.isFolder { pending.append(entry.path) }
            }
        }
    }

    private static func volume(of descriptor: Int32) throws(JobError) -> dev_t {
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw StagedFolder.failure(errno) }
        return info.st_dev
    }

    private static func openFolder(_ path: String, in parent: Int32, flags: Int32 = O_NOFOLLOW_ANY) throws(JobError)
        -> Int32
    {
        let descriptor = openat(parent, path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | flags)
        guard descriptor >= 0 else { throw StagedFolder.failure(errno) }
        return descriptor
    }

    /// `path` may lead through folders, never through a link.
    private static func unlink(_ path: String, in directory: Int32, flags: Int32 = 0) throws(JobError) {
        let code = StoredName.unlink(path, in: directory, flags: flags | AT_SYMLINK_NOFOLLOW_ANY)
        guard code == 0 || code == ENOENT else {
            throw code == ENOTEMPTY ? .publishFailed(errno: ENOTEMPTY) : StagedFolder.failure(code)
        }
    }
}
