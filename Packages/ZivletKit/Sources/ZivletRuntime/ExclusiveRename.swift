import Darwin
import Foundation
import ZivletEngineKit

/// A rename that never replaces anything. `renamex_np(RENAME_EXCL)` does it in one step; FAT and exFAT volumes refuse
/// that flag since macOS 27.2 (`ENOTSUP`), so there the name is first claimed with an empty file or folder, which the
/// kernel also creates exclusively, and the item is renamed over that placeholder. Only a program that writes into the
/// placeholder in the instant between the two calls could lose that write; those volumes offer nothing stricter.
public enum ExclusiveRename {
    /// Nil when it worked, else `errno` (`EEXIST` when the name is taken).
    public static func rename(_ source: URL, to target: URL) -> Int32? {
        rename(source.path, in: AT_FDCWD, to: target)
    }

    /// The same for the entry `name` of an opened folder, whatever that folder's path leads to now.
    static func rename(_ name: String, in folder: Int32, to target: URL) -> Int32? {
        let code = StoredName.rename(name, in: folder, to: target.path, in: AT_FDCWD, flags: UInt32(RENAME_EXCL))
        return code == ENOTSUP ? claimAndRename(name, in: folder, target.path) : code
    }

    private static func claimAndRename(_ source: String, in folder: Int32, _ target: String) -> Int32? {
        var info = stat()
        guard fstatat(folder, source, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return errno }
        let isFolder = (info.st_mode & S_IFMT) == S_IFDIR
        if let code = isFolder ? claimFolder(target) : claimFile(target) { return code }
        guard let code = StoredName.rename(source, in: folder, to: target, in: AT_FDCWD) else { return nil }
        _ = isFolder ? rmdir(target) : unlink(target)
        return code
    }

    private static func claimFolder(_ path: String) -> Int32? { mkdir(path, 0o700) == 0 ? nil : errno }

    private static func claimFile(_ path: String) -> Int32? {
        let descriptor = open(path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return errno }
        close(descriptor)
        return nil
    }
}
