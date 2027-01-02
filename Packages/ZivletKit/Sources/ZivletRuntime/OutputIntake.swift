import Darwin
import Foundation
import ZivletCore
import ZivletEngineKit

/// Takes an output out of the staging folder, which a worker shares, into the app's own. The app then works
/// on files no worker ever had: a descriptor it kept, or a link it swaps in, reaches none of them. Every item is opened
/// from its opened folder, through no link, and looked at through that descriptor.
struct OutputIntake: Sendable {
    /// What an output may hold.
    struct Rules: Sendable {
        /// Folders within one another; 0 for a file.
        var maxDepth = 0
        var maxItems = 1
        /// Links are made again as they are written. Where they lead shows only once everything is taken, so
        /// whoever allows them asks then (`StagedTree.check`).
        var allowsLinks = false
        /// Whether an item keeps who may read and run it, as an archive stores it (`OutputAttributes.keptMode`).
        var keepsPermissions = false
        /// Only an archive's items have dates of their own; every other output is made now.
        var keepsDates = false

        static let file = Rules()
        /// A flat folder of files.
        static let pages = Rules(maxDepth: 1, maxItems: PDFLimits.maxFolderItems)
        /// An extraction, whose links `Publisher.holdTree` checks. The folder around it is one level more than
        /// an archive's paths have.
        static let tree = Rules(
            maxDepth: ArchiveLimits.maxDepth + 1, maxItems: ArchiveLimits.maxEntries, allowsLinks: true,
            keepsPermissions: true, keepsDates: true)
    }

    enum Way: Sendable {
        /// A clone, or a copy where the volume has no clones.
        case copied
        /// The writer's file itself where the volume has no clones: only when its writer is gone.
        case moved
    }

    /// With its path in the output: empty for the output itself.
    struct Item: Sendable, Equatable {
        let path: String
        let isFolder: Bool
    }

    private struct Place {
        let source: Int32
        let target: Int32
        let depth: Int
        let path: String

        func path(of name: String) -> String { path.isEmpty ? name : path + "/" + name }
    }

    private static let tooMany = JobError.verificationFailed("The output folder holds too many files.")
    static let replaced = JobError.verificationFailed(StagedFile.replacedMessage)
    private static let chunk = 4 * 1_024 * 1_024
    private static let reading = O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK  // A FIFO must not hold the job up.

    let rules: Rules
    let way: Way
    let attributes: OutputAttributes

    private var calls: FileCalls { attributes.calls }

    /// Takes the entry `name` of `staging` into `target`, both opened. Every item, a folder before what is in it.
    func take(_ name: String, from staging: Int32, into target: Int32) throws(JobError) -> [Item] {
        var items: [Item] = []
        let file = try open(name, in: staging)
        defer { close(file) }
        let info = try OutputAttributes.status(of: file)
        if info.st_mode & S_IFMT == S_IFDIR, !(try StagedFolder.isPrivate(file)) { throw Self.replaced }
        let place = Place(source: staging, target: target, depth: 0, path: "")
        try take(file, info, name: name, path: "", at: place, &items)
        return items
    }

    private func take(
        _ file: Int32, _ info: stat, name: String, path: String, at place: Place, _ items: inout [Item]
    ) throws(JobError) {
        if Task.isCancelled { throw .cancelled }
        guard info.st_uid == geteuid() else { throw Self.replaced }
        switch info.st_mode & S_IFMT {
        case S_IFREG:
            guard info.st_nlink == 1 else { throw Self.replaced }
            items.append(Item(path: path, isFolder: false))
            try takeFile(file, info, name: name, at: place)
        case S_IFDIR:
            guard place.depth < rules.maxDepth else { throw Self.replaced }
            items.append(Item(path: path, isFolder: true))
            try takeFolder(file, info, name: name, path: path, at: place, &items)
        default: throw Self.replaced
        }
    }

    private func takeFolder(
        _ folder: Int32, _ info: stat, name: String, path: String, at place: Place, _ items: inout [Item]
    ) throws(JobError) {
        guard mkdirat(place.target, name, StagingDirectory.mode) == 0 else { throw Self.failure(errno) }
        let made = try open(name, in: place.target)
        defer { close(made) }
        let inside = Place(source: folder, target: made, depth: place.depth + 1, path: path)
        // With macOS's own file beside each, at most; more is too many, and need not be read.
        let most = 2 * (rules.maxItems + 1)
        let names = try StagedFolder.entries(of: folder, atMost: most)
        guard names.count < most else { throw Self.tooMany }
        // The app's copy gets a companion of its own where the volume needs one.
        let companions = try StagedFolder.companions(among: names, in: folder)
        for name in names where !companions.contains(name) {
            guard items.count <= rules.maxItems else {
                throw Self.tooMany
            }
            try takeEntry(name, at: inside, &items)
        }
        if rules.keepsDates { setTimes(of: made, from: info) }
        // The output's own folder is private only while it is staged.
        let isKept = rules.keepsPermissions && place.depth > 0
        try attributes.settle(
            made, from: .fresh, mode: isKept ? OutputAttributes.keptMode(info) : OutputAttributes.folderMode)
    }

    private func takeEntry(_ listed: String, at place: Place, _ items: inout [Item]) throws(JobError) {
        // Made again by the listed name, an item could get another one.
        let name = StoredName.written(listed, in: place.source)
        let path = place.path(of: name)
        if rules.allowsLinks, try takeLink(name, at: place) {
            items.append(Item(path: path, isFolder: false))
            return
        }
        let file = try open(name, in: place.source)
        defer { close(file) }
        try take(file, try OutputAttributes.status(of: file), name: name, path: path, at: place, &items)
    }

    // MARK: Files

    private func takeFile(_ file: Int32, _ info: stat, name: String, at place: Place) throws(JobError) {
        let origin = try bring(file, info, name: name, at: place)
        let taken = try open(name, in: place.target)
        defer { close(taken) }
        let now = try OutputAttributes.status(of: taken)
        guard now.st_mode & S_IFMT == S_IFREG, now.st_nlink == 1, now.st_size == info.st_size else {
            throw Self.replaced
        }
        try attributes.settle(
            taken, from: origin,
            mode: rules.keepsPermissions ? OutputAttributes.keptMode(info) : OutputAttributes.fileMode)
        if !rules.keepsDates { try attributes.setDatesToNow(of: taken) }
    }

    private func bring(_ file: Int32, _ info: stat, name: String, at place: Place) throws(JobError)
        -> OutputAttributes.Origin
    {
        switch calls.clone(file, place.target, name) {
        case 0: return .cloned
        case ENOSPC, EDQUOT: throw .diskFull
        case EEXIST: throw Self.replaced
        default: break  // No clones here; if something else is wrong, copying says so.
        }
        if way == .moved {
            if let code = StoredName.rename(name, in: place.source, to: name, in: place.target) {
                throw Self.failure(code)
            }
            return .moved
        }
        try copy(file, info, name: name, at: place)
        return .fresh
    }

    private func copy(_ file: Int32, _ info: stat, name: String, at place: Place) throws(JobError) {
        if let free = calls.freeBytes(place.target), free < info.st_size { throw .diskFull }
        let flags = O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC
        let copy = openat(place.target, name, flags, 0o600)
        guard copy >= 0 else { throw Self.failure(errno) }
        do throws(JobError) {
            try fill(copy, from: file, info)
        } catch {
            _ = calls.close(copy)
            throw error
        }
        // The bytes are on the drive already, so an interrupted close loses none.
        let closed = calls.close(copy)
        guard closed == 0 || closed == EINTR else { throw Self.failure(closed) }
    }

    /// A share may take every byte and say only now that it could not write them.
    private func sync(_ file: Int32) throws(JobError) {
        while true {
            let code = calls.sync(file)
            if code == 0 || FileCalls.isUnsupported(code) { return }
            guard code == EINTR else { throw Self.failure(code) }
        }
    }

    private func fill(_ copy: Int32, from file: Int32, _ info: stat) throws(JobError) {
        try Self.copyBytes(from: file, to: copy, count: Int64(info.st_size))
        // A writer that is still at it: what was copied is neither the old file nor the new one.
        let after = try OutputAttributes.status(of: file)
        guard after.st_size == info.st_size, Self.isSame(after.st_mtimespec, info.st_mtimespec) else {
            throw Self.replaced
        }
        if rules.keepsDates { setTimes(of: copy, from: info) }
        try sync(copy)
    }

    /// Exactly `count` bytes, so a file that keeps growing ends too.
    private static func copyBytes(from source: Int32, to target: Int32, count: Int64) throws(JobError) {
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: chunk, alignment: Int(getpagesize()))
        defer { buffer.deallocate() }
        var offset: Int64 = 0
        while offset < count {
            if Task.isCancelled { throw .cancelled }
            let wanted = Int(min(Int64(chunk), count - offset))
            let got = pread(source, buffer.baseAddress, wanted, offset)
            if got < 0, errno == EINTR { continue }
            guard got >= 0 else { throw failure(errno) }
            guard got > 0 else { throw replaced }
            try write(UnsafeRawBufferPointer(rebasing: buffer[..<got]), to: target, at: offset)
            offset += Int64(got)
        }
    }

    private static func write(_ bytes: UnsafeRawBufferPointer, to target: Int32, at start: Int64) throws(JobError) {
        var done = 0
        while done < bytes.count {
            let rest = UnsafeRawBufferPointer(rebasing: bytes[done...])
            let wrote = pwrite(target, rest.baseAddress, rest.count, start + Int64(done))
            if wrote < 0, errno == EINTR { continue }
            guard wrote > 0 else { throw failure(wrote == 0 ? EIO : errno) }
            done += wrote
        }
    }

    // MARK: Links

    /// False when `name` is no link. The link itself is never used: its text is read once and written into a new one,
    /// which has nothing else of the old one but its date.
    private func takeLink(_ name: String, at place: Place) throws(JobError) -> Bool {
        let target = try StagedTree.target(of: name, in: place.source)
        guard !target.isEmpty else { return false }
        var info = stat()
        guard fstatat(place.source, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw Self.failure(errno) }
        guard info.st_uid == geteuid() else { throw Self.replaced }
        let made = (target.map(CChar.init(bitPattern:)) + [0]).withUnsafeBufferPointer { text in
            text.baseAddress.map { symlinkat($0, place.target, name) } ?? -1
        }
        guard made == 0 else { throw Self.failure(errno) }
        if rules.keepsDates {
            // Best effort, as for a file.
            _ = utimensat(place.target, name, [info.st_atimespec, info.st_mtimespec], AT_SYMLINK_NOFOLLOW)
        }
        return true
    }

    // MARK: Support

    private func open(_ name: String, in folder: Int32) throws(JobError) -> Int32 {
        let file = openat(folder, name, Self.reading)
        guard file >= 0 else { throw Self.failure(errno) }
        return file
    }

    /// Best effort: dates are no part of what is checked.
    private func setTimes(of file: Int32, from info: stat) {
        _ = futimens(file, [info.st_atimespec, info.st_mtimespec])
    }

    private static func isSame(_ one: timespec, _ other: timespec) -> Bool {
        one.tv_sec == other.tv_sec && one.tv_nsec == other.tv_nsec
    }

    static func failure(_ code: Int32) -> JobError {
        switch code {
        case ENOENT, ELOOP, ENOTDIR, EEXIST: replaced
        case ENOSPC, EDQUOT: .diskFull
        default: .publishFailed(errno: code)
        }
    }
}
