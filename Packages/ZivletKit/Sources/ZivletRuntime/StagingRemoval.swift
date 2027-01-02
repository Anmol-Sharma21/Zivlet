import Darwin
import Foundation
import ZivletCore
import ZivletEngineKit

/// Empties a staging folder whatever the worker left there: folders within folders, files it made unremovable, links.
/// Everything goes through opened folders and no link is followed. A folder's own folders are first moved up
/// beside it, so depth costs no descriptors. It does not stop on a cancel: what a cancelled job staged is removed in
/// that job's cancelled task.
enum StagingRemoval {
    /// A worker that keeps adding must not keep the app here, but a slow drive may need long for a large extraction:
    /// the time only counts once more is gone than an output may hold.
    struct Budget {
        var deadline = ContinuousClock.now + .seconds(20)
        var freeItems = 2 * ArchiveLimits.maxEntries

        mutating func spend() throws(JobError) {
            freeItems -= 1
            guard freeItems >= 0 || ContinuousClock.now < deadline else { throw .publishFailed(errno: ETIMEDOUT) }
        }
    }

    /// Names read at once: a worker may have left any number.
    private static let batch = 10_000

    static func empty(_ folder: Int32, budget: Budget = Budget()) throws(JobError) {
        var budget = budget
        _ = try drain(folder, &budget) { (name: String, budget: inout Budget) throws(JobError) in
            try isFolder(name, in: folder)
                ? removeFolder(name, in: folder, &budget) : unlink(name, in: folder)
        }
    }

    /// Takes every entry out of an opened folder; `take` says whether it did. One round that gets nothing out is
    /// followed by no other: the drive lists names that it does not find.
    private static func drain(
        _ folder: Int32, _ budget: inout Budget, _ take: (String, inout Budget) throws(JobError) -> Bool
    ) throws(JobError) -> Bool {
        var (hasTakenAny, isStuck) = (false, false)
        while true {
            let names = try StagedFolder.entries(of: folder, atMost: batch)
            if names.isEmpty { return hasTakenAny }
            guard !isStuck else { throw .publishFailed(errno: ENOENT) }
            isStuck = true
            for name in names {
                try budget.spend()
                if try take(name, &budget) { (hasTakenAny, isStuck) = (true, false) }
            }
        }
    }

    private static func isFolder(_ name: String, in folder: Int32) throws(JobError) -> Bool {
        var info = stat()
        guard fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return false }
            throw .publishFailed(errno: errno)
        }
        return info.st_mode & S_IFMT == S_IFDIR
    }

    private static func removeFolder(_ name: String, in parent: Int32, _ budget: inout Budget) throws(JobError) -> Bool
    {
        loosen(name, in: parent)
        let folder = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard folder >= 0 else {
            if errno == ENOENT { return false }
            throw .publishFailed(errno: errno)
        }
        defer { close(folder) }
        let hasTakenAny = try drain(folder, &budget) { (child: String, _: inout Budget) throws(JobError) in
            try isFolder(child, in: folder) ? moveUp(child, from: folder, to: parent) : unlink(child, in: folder)
        }
        // Full again: the worker is still at it, and the next round finds the folder.
        do {
            return try unlink(name, in: parent, flags: AT_REMOVEDIR) || hasTakenAny
        } catch .publishFailed(errno: ENOTEMPTY) {
            return true
        }
    }

    private static func moveUp(_ child: String, from folder: Int32, to parent: Int32) throws(JobError) -> Bool {
        loosen(child, in: folder)
        guard let code = StoredName.rename(child, in: folder, to: UUID().uuidString, in: parent) else { return true }
        guard code == ENOENT else { throw .publishFailed(errno: code) }
        return false
    }

    /// False when nothing of that name is found.
    private static func unlink(_ name: String, in folder: Int32, flags: Int32 = 0) throws(JobError) -> Bool {
        var code = StoredName.unlink(name, in: folder, flags: flags)
        if code != 0, code != ENOENT {
            loosen(name, in: folder)
            code = StoredName.unlink(name, in: folder, flags: flags)
        }
        guard code == 0 || code == ENOENT else { throw .publishFailed(errno: code) }
        return code == 0
    }

    /// Takes the flags and the mode off that keep an entry from being opened or removed. What is not possible shows in
    /// the next step.
    static func loosen(_ name: String, in folder: Int32) {
        var list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        list.commonattr = attrgroup_t(ATTR_CMN_FLAGS)
        var flags: UInt32 = 0
        _ = setattrlistat(folder, name, &list, &flags, MemoryLayout<UInt32>.size, UInt32(FSOPT_NOFOLLOW))
        _ = fchmodat(folder, name, StagingDirectory.mode, AT_SYMLINK_NOFOLLOW)
    }
}
