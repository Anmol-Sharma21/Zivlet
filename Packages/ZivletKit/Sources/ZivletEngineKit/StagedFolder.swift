import Darwin
import Foundation
import ZivletCore

/// The folder a job fills when it writes several files: `.zivlet-<job>/staged`, private (0700), flat, every
/// item created exclusively. It is checked before it is published, and removed with its items after a failure. Every
/// step works on the opened folder, inside the opened `.zivlet-<job>` folder, and follows a symlink at neither, so one
/// swapped for a link is refused, and what the link points to is left alone.
public enum StagedFolder {
    /// What a checked folder holds: its item names as they were given (`StoredName.written`), sorted, and the sum of their sizes.
    public struct Contents: Sendable, Equatable {
        public let names: [String]
        public let byteCount: Int64
    }

    static let mode: mode_t = 0o700
    static let itemMode: mode_t = 0o644

    /// Releases the empty file the runtime claimed for the job and makes the folder in its place; fails when anything
    /// is there already.
    public static func make(for workspace: JobWorkspace) throws(JobError) -> URL {
        try make(replacing: workspace.stagedFile)
    }

    public static func make(replacing stagedFile: URL) throws(JobError) -> URL {
        try StagedFile.check(stagedFile)
        let folder = JobWorkspace.stagedFolder(of: stagedFile)
        let staging = try openDirectory(stagedFile.deletingLastPathComponent().path)
        defer { close(staging) }
        guard unlinkat(staging, stagedFile.lastPathComponent, 0) == 0 || errno == ENOENT else { throw failure(errno) }
        guard mkdirat(staging, folder.lastPathComponent, mode) == 0 else { throw failure(errno) }
        return folder
    }

    /// A new, empty item open for writing; `name` must be one safe path component (`OutputName`'s rules) that is not
    /// taken.
    public static func createItem(named name: String, in folder: URL) throws(JobError) -> FileHandle {
        try checkName(name)
        let directory = try open(folder)
        defer { close(directory) }
        let item = openat(
            directory, StoredName.form(name, in: directory), O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC,
            itemMode)
        guard item >= 0 else { throw failure(errno) }
        return FileHandle(fileDescriptor: item, closeOnDealloc: true)
    }

    /// Where `name` lies in the folder, for a writer that creates it itself (exclusively); same rule for the name.
    public static func item(named name: String, in folder: URL) throws(JobError) -> URL {
        try checkName(name)
        return StoredName.form(folder.appending(path: name, directoryHint: .notDirectory))
    }

    private static func checkName(_ name: String) throws(JobError) {
        guard isSafeName(name) else { throw .internalInvariant("An item's name must be one safe path component.") }
    }

    /// The folder must be a private one of this user, and hold at most `limit` entries, each a regular file of this
    /// user with one link. On a volume without extended attributes (FAT, exFAT) macOS keeps an item's attributes in a
    /// `._<item>` file beside it; those are checked too, but they are not items.
    @discardableResult
    public static func check(_ folder: URL, limit: Int = PDFLimits.maxFolderItems) throws(JobError) -> Contents {
        let directory = try open(folder)
        defer { close(directory) }
        return try check(directory, limit: limit)
    }

    private static func check(_ directory: Int32, limit: Int) throws(JobError) -> Contents {
        guard try isPrivate(directory) else { throw replaced }
        let names = try entries(of: directory)
        let companions = try companions(among: names, in: directory)
        let items = Set(names).subtracting(companions)
        guard items.count <= limit else { throw .verificationFailed("The output folder holds too many files.") }
        var byteCount: Int64 = 0
        for name in names {
            var info = stat()
            guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw failure(errno) }
            guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(), info.st_nlink == 1 else { throw replaced }
            if items.contains(name) { byteCount += Int64(info.st_size) }
        }
        return Contents(
            names: items.map { StoredName.written($0, in: directory) }.sorted(), byteCount: byteCount)
    }

    /// Removes the folder with its files and links (or only the items `names`, when given), one level deep; a link in
    /// the folder's own place is removed as a link. Already gone is fine. A subfolder that holds something stays, and
    /// so does the folder then. The path to the folder is taken as it is: this one is for a published folder, and
    /// `remove(named:in:)` for one still in its staging folder.
    public static func remove(_ folder: URL, only names: [String]? = nil) throws(JobError) {
        try remove(folder.path, in: AT_FDCWD, only: names)
    }

    /// The entry `name` of an opened directory, whatever its path leads to now, and everything in it: a job that was
    /// stopped may have left a tree.
    public static func remove(named name: String, in directory: Int32) throws(JobError) {
        var info = stat()
        guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFDIR else {
            return try remove(name, in: directory, only: nil)
        }
        try StagedTree.remove(named: name, in: directory)
    }

    private static func remove(_ path: String, in directory: Int32, only names: [String]?) throws(JobError) {
        var info = stat()
        guard fstatat(directory, path, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return }
            throw failure(errno)
        }
        let isFolder = info.st_mode & S_IFMT == S_IFDIR
        if isFolder { try removeItems(of: path, in: directory, only: names) }
        let flag = isFolder ? AT_REMOVEDIR : 0
        try unlink(path, in: directory, flag)
    }

    /// A directory; where the volume keeps ownership, also owned by this user and closed to everyone else.
    public static func isPrivate(_ info: stat, volumeIgnoresOwnership: Bool) -> Bool {
        guard info.st_mode & S_IFMT == S_IFDIR else { return false }
        if volumeIgnoresOwnership { return true }
        return info.st_uid == geteuid() && info.st_mode & 0o077 == 0
    }

    private static func removeItems(of path: String, in parent: Int32, only names: [String]?) throws(JobError) {
        let directory = try openDirectory(path, in: parent)
        defer { close(directory) }
        try checkNoMount(directory)
        let doomed = if let names { names } else { try entries(of: directory) }
        for name in doomed {
            var info = stat()
            guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { continue }  // Already gone.
            let flag = info.st_mode & S_IFMT == S_IFDIR ? AT_REMOVEDIR : 0
            try unlink(name, in: directory, flag)
        }
    }

    private static func unlink(_ path: String, in directory: Int32, _ flags: Int32) throws(JobError) {
        let code = StoredName.unlink(path, in: directory, flags: flags)
        guard code == 0 || code == ENOENT else { throw failure(code) }
    }

    /// The staged folder through its staging folder, neither of them a link.
    static func open(_ folder: URL) throws(JobError) -> Int32 {
        let staging = try openDirectory(folder.deletingLastPathComponent().path)
        defer { close(staging) }
        let directory = try openDirectory(folder.lastPathComponent, in: staging)
        do {
            try checkNoMount(directory)
        } catch {
            close(directory)
            throw error
        }
        return directory
    }

    /// A volume mounted on the opened folder hides the job's own one, and what it holds is not the job's.
    static func checkNoMount(_ directory: Int32) throws(JobError) {
        var info = stat()
        var parent = stat()
        guard fstat(directory, &info) == 0, fstatat(directory, "..", &parent, AT_SYMLINK_NOFOLLOW) == 0 else {
            throw failure(errno)
        }
        guard info.st_dev == parent.st_dev else { throw replaced }
    }

    private static func openDirectory(_ path: String, in parent: Int32 = AT_FDCWD) throws(JobError) -> Int32 {
        let directory = openat(parent, path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw failure(errno) }
        return directory
    }

    public static func isPrivate(_ directory: Int32) throws(JobError) -> Bool {
        var info = stat()
        var volume = statfs()
        guard fstat(directory, &info) == 0, fstatfs(directory, &volume) == 0 else { throw failure(errno) }
        return isPrivate(info, volumeIgnoresOwnership: volume.f_flags & UInt32(MNT_IGNORE_OWNERSHIP) != 0)
    }

    /// Every name in the opened folder but `.` and `..`, in the volume's order; the first `most` of them only, since a
    /// worker can leave more than the app has memory for.
    public static func entries(of directory: Int32, atMost most: Int = .max) throws(JobError) -> [String] {
        let copy = openat(directory, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)  // `closedir` closes what it is given.
        guard copy >= 0 else { throw failure(errno) }
        guard let stream = fdopendir(copy) else {
            let code = errno
            close(copy)
            throw failure(code)
        }
        defer { closedir(stream) }
        var names: [String] = []
        errno = 0
        while names.count < most, let entry = readdir(stream) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) { tuple in
                tuple.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) {
                    String(cString: $0)
                }
            }
            if name != ".", name != ".." { names.append(name) }
            errno = 0
        }
        guard errno == 0 else { throw failure(errno) }
        return names
    }

    private static let companionPrefix = "._"

    /// The `._<item>` files that macOS keeps for the items beside them. Only a volume without extended attributes has
    /// any; on every other one such a file is an item like the rest, and not one a job writes.
    public static func companions(among names: [String], in directory: Int32) throws(JobError) -> Set<String> {
        let candidates = names.filter { $0.hasPrefix(companionPrefix) }
        guard !candidates.isEmpty, try !keepsAttributes(directory) else { return [] }
        let all = Set(names)
        return Set(candidates.filter { all.contains(String($0.dropFirst(companionPrefix.count))) })
    }

    /// The same for one path; false when the folder around it cannot be read.
    public static func isCompanion(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        guard name.hasPrefix(companionPrefix) else { return false }
        let parent = Darwin.open((path as NSString).deletingLastPathComponent, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard parent >= 0 else { return false }
        defer { close(parent) }
        let item = String(name.dropFirst(companionPrefix.count))
        var info = stat()
        guard !item.isEmpty, fstatat(parent, item, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return false }
        return (try? companions(among: [name, item], in: parent))?.isEmpty == false
    }

    /// Whether the volume of an opened folder stores extended attributes itself.
    private static func keepsAttributes(_ directory: Int32) throws(JobError) -> Bool {
        struct Reply {
            var length: UInt32 = 0
            var capabilities = vol_capabilities_attr_t()
        }
        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.volattr = attrgroup_t(ATTR_VOL_INFO) | attrgroup_t(ATTR_VOL_CAPABILITIES)
        var volume = statfs()
        guard fstatfs(directory, &volume) == 0 else { throw failure(errno) }
        // Volume attributes are only given for the volume's root.
        let root = withUnsafeBytes(of: volume.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        var reply = Reply()
        guard getattrlist(root, &request, &reply, MemoryLayout<Reply>.size, 0) == 0 else { throw failure(errno) }
        let interfaces = Int(VOL_CAPABILITIES_INTERFACES)
        return withUnsafeBytes(of: reply.capabilities.capabilities) { bytes in
            bytes.load(fromByteOffset: interfaces * MemoryLayout<UInt32>.size, as: UInt32.self)
                & UInt32(VOL_CAP_INT_EXTENDED_ATTR) != 0
        }
    }

    /// One safe path component, by `OutputName`'s rules.
    public static func isSafeName(_ name: String) -> Bool {
        let parts = name as NSString
        let ext = parts.pathExtension
        let stem = ext.isEmpty ? name : String(name.dropLast(ext.count + 1))
        return (try? OutputName(stem: stem, ext: ext.isEmpty ? nil : ext))?.rendered() == name
    }

    static let replaced = JobError.verificationFailed(StagedFile.replacedMessage)

    static func failure(_ code: Int32) -> JobError {
        switch code {
        case EEXIST, ELOOP, ENOTDIR: replaced
        case ENOSPC, EDQUOT: .diskFull
        default: .publishFailed(errno: code)
        }
    }
}
