import Darwin
import Foundation
import ZivletCore
import ZivletEngineKit

/// The private folder a job stages in: `<destination>/.zivlet-<job>`, made with `mkdir(0700)` (which fails
/// if anything, a symlink included, already has the name) and checked on the opened descriptor before the staged
/// file is created inside it with `openat(O_EXCL | O_NOFOLLOW)`. Another user cannot add or swap entries in a 0700
/// folder this user owns, so the window between the staged-file checks and the writers' opens is closed. Volumes
/// that ignore ownership (exFAT, some SMB mounts) report every file as the current user's: there is no other user to
/// keep out, so only the type is checked there.
enum StagingDirectory {
    static let mode: mode_t = 0o700
    static let stagedName = JobWorkspace.stagedFileStem

    /// Creates the folder and an empty staged file `staged.<ext>` in it.
    static func claim(in destination: URL, job: JobID, ext: String) throws(JobError) -> URL {
        let folder = destination.appending(
            path: "\(Publisher.stagingPrefix)\(job)", directoryHint: .isDirectory)
        guard mkdir(folder.path, mode) == 0 else { throw Publisher.claimError(errno, folder: destination) }
        let dirFD = try openPrivate(folder)
        defer { close(dirFD) }
        let name = "\(stagedName).\(ext)"
        let fd = openat(dirFD, name, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard fd >= 0 else {
            let error = Publisher.claimError(errno, folder: destination)
            rmdir(folder.path)
            throw error
        }
        close(fd)
        return folder.appending(path: name, directoryHint: .notDirectory)
    }

    /// The app's own folder beside a job's staging folder, where its output is held until it is published. Its name
    /// begins like the staging folder's, and no worker is ever given it.
    static func heldFolder(of staged: URL) -> URL? {
        guard let folder = folder(of: staged), folder.pathExtension != heldExtension else { return nil }
        return folder.deletingLastPathComponent()
            .appending(path: "\(folder.lastPathComponent).\(heldExtension)", directoryHint: .isDirectory)
    }

    private static let heldExtension = "out"

    static func claimHeld(for staged: URL) throws(JobError) -> URL {
        guard let folder = heldFolder(of: staged) else { throw .invalidDestination }
        guard mkdir(folder.path, mode) == 0 else {
            throw Publisher.claimError(errno, folder: folder.deletingLastPathComponent())
        }
        return folder
    }

    static func openPrivate(_ folder: URL) throws(JobError) -> Int32 {
        let directory = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw .verificationFailed(StagedFile.replacedMessage) }
        do {
            try checkPrivate(directory)
        } catch {
            close(directory)
            throw error
        }
        return directory
    }

    /// The opened folder must still be the private one `mkdir` made; a swapped one is left alone.
    private static func checkPrivate(_ dirFD: Int32) throws(JobError) {
        var info = stat()
        var volume = statfs()
        guard fstat(dirFD, &info) == 0, fstatfs(dirFD, &volume) == 0 else { throw .publishFailed(errno: errno) }
        let ignoresOwnership = volume.f_flags & UInt32(MNT_IGNORE_OWNERSHIP) != 0
        guard isPrivate(info, volumeIgnoresOwnership: ignoresOwnership) else {
            throw .verificationFailed(StagedFile.replacedMessage)
        }
    }

    /// A directory; where the volume keeps ownership, also owned by this user and closed to everyone else.
    static func isPrivate(_ info: stat, volumeIgnoresOwnership: Bool) -> Bool {
        StagedFolder.isPrivate(info, volumeIgnoresOwnership: volumeIgnoresOwnership)
    }

    /// The staging folder of a staged file, when it is one (by name, so nothing else is ever removed).
    static func folder(of stagedFile: URL) -> URL? {
        let folder = stagedFile.deletingLastPathComponent()
        return folder.lastPathComponent.hasPrefix(Publisher.stagingPrefix) ? folder : nil
    }

    /// Whether nothing of the staging folder is left, as opposed to a drive that is away: only the folder it was in
    /// can say so.
    static func isGone(_ entry: URL) -> Bool {
        var info = stat()
        guard lstat(entry.path, &info) != 0, errno == ENOENT else { return false }
        return stat(entry.deletingLastPathComponent().path, &info) == 0
    }

    /// Removes a job's two folders with whatever is in them: what the app holds, then the staging folder, where a
    /// worker may have left anything. Already gone is fine, if the destination is there to say so. Each folder is
    /// opened without following a link and everything in it is removed through that. A link or file in a folder's place
    /// goes itself, and what the link points to is left alone. Outside a staging folder only the staged file is
    /// removed.
    static func remove(_ stagedFile: URL) throws(JobError) {
        guard let folder = folder(of: stagedFile) else {
            guard unlink(stagedFile.path) == 0 || errno == ENOENT else { throw .publishFailed(errno: errno) }
            return
        }
        let held = Result { () throws(JobError) in
            if let held = heldFolder(of: stagedFile) { try removeFolder(held) }
        }
        try removeFolder(folder)
        try held.get()
    }

    /// Which of a job's folders are still there, with the one for its input in the temporary folder.
    static func left(of stagedFile: URL) -> [URL] {
        [PrivateInput.awayFolder(for: stagedFile), folder(of: stagedFile), heldFolder(of: stagedFile)].compactMap(
            \.self
        ).filter { !isGone($0) }
    }

    static func removeFolder(_ folder: URL, budget: StagingRemoval.Budget = .init()) throws(JobError) {
        guard let directory = try openedToEmpty(folder) else {
            guard isGone(folder) else { throw .publishFailed(errno: ENOENT) }
            return
        }
        defer { close(directory) }
        try StagingRemoval.empty(directory, budget: budget)
        try takeAway(folder, flags: AT_REMOVEDIR)
    }

    /// Already gone is fine, but not only by the name given (`StoredName`): a moved item has the user's.
    private static func takeAway(_ url: URL, flags: Int32 = 0) throws(JobError) {
        let code = StoredName.unlink(url.path, in: AT_FDCWD, flags: flags)
        guard code == 0 || code == ENOENT else { throw .publishFailed(errno: code) }
    }

    /// Nil when nothing is there any more: a link or a file that has the folder's name, which holds the job's ID, is
    /// unlinked.
    private static func openedToEmpty(_ folder: URL) throws(JobError) -> Int32? {
        do {
            return try opened(folder)
        } catch .verificationFailed {
            try takeAway(folder)
            return nil
        }
    }

    /// Opens the folder that holds a staged output, and follows no link from the staging folder on. An output that is
    /// in no staging folder was made by the app itself.
    static func openFolder(holding staged: URL) throws(JobError) -> Int32 {
        let parent = staged.deletingLastPathComponent()
        let parts = parent.pathComponents
        guard let top = parts.lastIndex(where: { $0.hasPrefix(Publisher.stagingPrefix) }) else {
            let directory = open(parent.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            guard directory >= 0 else { throw .publishFailed(errno: errno) }
            return directory
        }
        let staging = NSString.path(withComponents: Array(parts[...top]))
        guard var directory = try opened(URL(filePath: staging, directoryHint: .isDirectory)) else {
            throw .publishFailed(errno: ENOENT)
        }
        for name in parts[(top + 1)...] {
            let next = openat(directory, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            close(directory)
            guard next >= 0 else { throw .verificationFailed(StagedFile.replacedMessage) }
            directory = next
        }
        return directory
    }

    /// Nil when nothing is there.
    private static func opened(_ folder: URL) throws(JobError) -> Int32? {
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        var directory = Darwin.open(folder.path, flags)
        if directory < 0, errno == EACCES {  // The worker took the app's access away.
            StagingRemoval.loosen(folder.path, in: AT_FDCWD)
            directory = Darwin.open(folder.path, flags)
        }
        guard directory < 0 else { return directory }
        switch errno {
        case ENOENT: return nil
        case ELOOP, ENOTDIR: throw .verificationFailed(StagedFile.replacedMessage)
        default: throw .publishFailed(errno: errno)
        }
    }
}
