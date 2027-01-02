import Darwin
import Foundation
import ZivletCore
import ZivletEngineKit

/// Creates an extraction's files and folders inside the job's staged folder: only from a destination's own
/// parts, each folder opened from the last one, everything created exclusively and through no link. What is there
/// already was not made by this archive under this name, so it is never opened. libarchive's own writer is not used: it
/// would restore owners, attributes and flags.
final class TreeWriter {
    private struct Attributes {
        let permissions: UInt16
        let modified: timespec?
    }

    private static let privateFile: mode_t = 0o600
    private static let privateFolder: mode_t = 0o700
    private static let impliedFolder: UInt16 = 0o755
    private static let copyBytes = 1 << 20
    /// The disk does not take this name: FAT forbids some characters, drops a dot at the end, and knows a file by a
    /// second, short name too.
    private static let refusals: Set<Int32> = [EEXIST, EINVAL, EILSEQ, ENAMETOOLONG, ENOTDIR]

    /// The disk has no links: some network shares.
    private static let withoutLinks: Set<Int32> = [ENOTSUP, EOPNOTSUPP, ENOSYS, EPERM]

    /// `symlinkat`, which tests replace: a disk without links is hard to come by.
    typealias LinkCall = (_ target: String, _ folder: Int32, _ name: String) -> Int32

    private let root: Int32
    private let link: LinkCall
    /// The folders made for a link and nothing else so far, each before those in it.
    private var linkFolders: [String] = []
    /// Names are made decomposed: see `StoredName`.
    private let decomposes: Bool
    /// The folders made so far, by path.
    private var folders: [String: Attributes] = [:]
    /// The folder the last item went into.
    private var parent: (path: String, descriptor: Int32)?

    init(_ folder: URL, link: @escaping LinkCall = { symlinkat($0, $1, $2) }) throws(JobError) {
        self.link = link
        root = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        decomposes = root >= 0 && StoredName.decomposes(root)
        guard root >= 0 else { throw Self.failure(errno) }
    }

    deinit {
        if let parent { close(parent.descriptor) }
        close(root)
    }

    /// Makes a folder, with those around it. False: the disk does not take it.
    func makeFolder(_ destination: ArchiveDestination, permissions: UInt16, modified: timespec) throws(JobError) -> Bool
    {
        let parts = parts(of: destination)
        guard try ensure(parts) else { return false }
        let path = Self.path(parts)
        folders[path] = Attributes(permissions: permissions, modified: modified)
        return true
    }

    /// Makes a file and lets `fill` write it. False when the disk does not take it; then `fill` is not called.
    func makeFile(
        _ destination: ArchiveDestination, permissions: UInt16, modified: timespec,
        _ fill: (Int32) throws(JobError) -> Void
    ) throws(JobError) -> Bool {
        guard let file = try createFile(destination) else { return false }
        do throws(JobError) {
            try fill(file)
        } catch {
            close(file)
            throw error
        }
        Self.set(Attributes(permissions: permissions, modified: modified), on: file)
        // A network volume may say only now that the last bytes did not arrive.
        guard close(file) == 0 else { throw Self.failure(errno) }
        return true
    }

    /// A new file, which the caller closes; nil when the disk does not take it.
    func createFile(_ destination: ArchiveDestination) throws(JobError) -> Int32? {
        let parts = parts(of: destination)
        guard let name = parts.last, try ensure(Array(parts.dropLast())) else { return nil }
        let folder = try enter(Self.path(Array(parts.dropLast())))
        let file = openat(folder, name, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, Self.privateFile)
        if file < 0, Self.refusals.contains(errno) { return nil }
        guard file >= 0 else { throw Self.failure(errno) }
        return file
    }

    /// Makes a link, after everything else. False when the disk does not take it.
    func makeLink(_ destination: ArchiveDestination, to target: String, modified: timespec) throws(JobError) -> Bool {
        let parts = parts(of: destination)
        guard let name = parts.last, try ensure(Array(parts.dropLast()), forLink: true) else { return false }
        let folder = try enter(Self.path(Array(parts.dropLast())))
        guard link(target, folder, name) == 0 else {
            if Self.refusals.contains(errno) || Self.withoutLinks.contains(errno) { return false }
            throw Self.failure(errno)
        }
        _ = utimensat(folder, name, [modified, modified], AT_SYMLINK_NOFOLLOW)
        return true
    }

    /// Takes a link away again.
    func removeLink(_ destination: ArchiveDestination) throws(JobError) {
        let parts = parts(of: destination)
        let folder = try enter(Self.path(Array(parts.dropLast())))
        let code = parts.last.map { StoredName.unlink($0, in: folder) } ?? EINVAL
        guard code == 0 else { throw Self.failure(code) }
    }

    /// The links among `links` that the disk leads elsewhere than `names` says.
    func misled(_ links: [Int], of names: LinkTree, _ flag: CancellationFlag) throws(JobError) -> [Int] {
        var disk = LinkDisk(root, names)
        var misled: [Int] = []
        for link in links {
            if flag.isCancelled { throw .cancelled }
            if !disk.agrees(on: link) { misled.append(link) }
        }
        return misled
    }

    /// Takes the folders away again that were made for links which are not there.
    func removeEmptyLinkFolders() throws(JobError) {
        if let parent { close(parent.descriptor) }
        parent = nil
        for path in linkFolders.reversed() {
            let code = StoredName.unlink(path, in: root, flags: AT_REMOVEDIR | AT_SYMLINK_NOFOLLOW_ANY)
            if code == 0 {
                folders[path] = nil
            } else if code != ENOTEMPTY {
                throw Self.failure(code)
            }
        }
        linkFolders = []
    }

    func write(_ bytes: UnsafeRawBufferPointer, to file: Int32) throws(JobError) {
        var rest = bytes
        while !rest.isEmpty {
            let count = Darwin.write(file, rest.baseAddress, rest.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { throw Self.failure(errno) }
            rest = UnsafeRawBufferPointer(rebasing: rest[count...])
        }
    }

    /// Reads a file made before, for a hardlink that becomes a copy of it. `body` gets each part with its place.
    func read(_ source: ArchiveDestination, _ body: (Int64, UnsafeRawBufferPointer) throws(JobError) -> Void)
        throws(JobError)
    {
        let file = openat(root, Self.path(parts(of: source)), O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard file >= 0 else { throw Self.failure(errno) }
        defer { close(file) }
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: Self.copyBytes, alignment: 16)
        defer { buffer.deallocate() }
        var place: Int64 = 0
        while true {
            let count = pread(file, buffer.baseAddress, buffer.count, off_t(place))
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { throw Self.failure(errno) }
            guard count > 0 else { return }
            try body(place, UnsafeRawBufferPointer(rebasing: buffer[..<count]))
            place += Int64(count)
        }
    }

    /// Gives the folders theirs, the deepest first: a folder's date changes while it is filled, and one that is closed
    /// to its owner takes no more files.
    func finishFolders() throws(JobError) {
        if let parent { close(parent.descriptor) }
        parent = nil
        for (path, attributes) in folders.sorted(by: { $0.key.utf8.count > $1.key.utf8.count }) {
            let folder = openat(root, path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
            guard folder >= 0 else { throw Self.failure(errno) }
            Self.set(attributes, on: folder)
            close(folder)
        }
    }

    /// A volume without permissions, or whose dates start later (FAT), refuses these, and the contents matter more.
    private static func set(_ attributes: Attributes, on file: Int32) {
        _ = fchmod(file, mode_t(attributes.permissions))
        guard let modified = attributes.modified else { return }
        _ = futimens(file, [modified, modified])
    }

    /// Makes the folders in the path that are not there. False when the disk does not take one of them, or has
    /// something else in its place.
    private func ensure(_ parts: [String], forLink: Bool = false) throws(JobError) -> Bool {
        for end in parts.indices {
            let path = Self.path(Array(parts[...end]))
            guard folders[path] == nil else { continue }
            let folder = try enter(Self.path(Array(parts[..<end])))
            guard mkdirat(folder, parts[end], Self.privateFolder) == 0 else {
                if Self.refusals.contains(errno) { return false }
                throw Self.failure(errno)
            }
            folders[path] = Attributes(permissions: Self.impliedFolder, modified: nil)
            if forLink { linkFolders.append(path) }
        }
        return true
    }

    /// Opens a folder made before; entries come folder by folder, so the last one is kept open.
    private func enter(_ path: String) throws(JobError) -> Int32 {
        guard !path.isEmpty else { return root }
        if let parent, parent.path == path { return parent.descriptor }
        let descriptor = openat(root, path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard descriptor >= 0 else { throw Self.failure(errno) }
        if let parent { close(parent.descriptor) }
        parent = (path, descriptor)
        return descriptor
    }

    private func parts(of destination: ArchiveDestination) -> [String] {
        decomposes ? destination.parts.map { StoredName.form($0, in: root) } : destination.parts
    }

    private static func path(_ parts: [String]) -> String { parts.joined(separator: "/") }

    private static func failure(_ code: Int32) -> JobError {
        code == ENOSPC || code == EDQUOT ? .diskFull : .publishFailed(errno: code)
    }
}
