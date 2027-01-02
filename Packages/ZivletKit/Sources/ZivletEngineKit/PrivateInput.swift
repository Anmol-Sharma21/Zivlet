import Darwin
import Foundation
import Synchronization
import ZivletCore

/// Where an engine keeps its copy of the user's file while a job runs: beside the staged file, where it can
/// be a clone, or, when that volume cannot keep it from others, in a folder for the job in the user's own temporary
/// folder. A volume that ignores ownership does not hold the copy to mode 0600, and on a network share another
/// computer can change it. The staging clean-up removes both.
public enum PrivateInput {
    private static let suffix = "input"
    private static let folderPrefix = "app.zivlet.input"
    private static let folderMode: mode_t = 0o700
    /// Left free on the boot volume, as on the destination's.
    private static let reserveBytes: Int64 = 512 * 1_024 * 1_024
    private static let message = "The file could not be copied to the temporary folder."

    /// The copy's place. It depends only on the staged file and its volume, so each step of a job finds it.
    public static func place(for stagedFile: URL) -> URL {
        let beside = StagedFile.temporary(beside: stagedFile, suffix: suffix)
        guard !keepsPrivate(stagedFile.deletingLastPathComponent()) else { return beside }
        return awayFolder(for: stagedFile)
            .appending(path: beside.lastPathComponent, directoryHint: .notDirectory)
    }

    /// The copy's place, with its folder made and, away from the destination, room for `byteCount` bytes.
    public static func claim(for stagedFile: URL, byteCount: Int64) throws(JobError) -> URL {
        let place = place(for: stagedFile)
        let folder = awayFolder(for: stagedFile)
        guard place.deletingLastPathComponent().path == folder.path else { return place }
        if let free = freeBytes(temporaryFolder), free - reserveBytes < byteCount { throw .diskFull }
        try make(folder)
        return place
    }

    /// The job's folder in the temporary folder, made for the sandboxed worker, which may write in it but not beside it.
    /// It must be new: the grant for it may not be for something a worker put there. Nil when the copy goes beside the staged file.
    public static func makeAwayFolder(for stagedFile: URL) throws(JobError) -> URL? {
        let folder = awayFolder(for: stagedFile)
        guard place(for: stagedFile).deletingLastPathComponent().path == folder.path else { return nil }
        guard mkdir(folder.path, folderMode) == 0 else {
            throw errno == ENOSPC || errno == EDQUOT ? .diskFull : .writeFailed(message)
        }
        return folder
    }

    /// The temporary folder the app uses. A sandboxed process is told of another, in its container.
    public static func useTemporaryFolder(_ folder: URL) { given.withLock { $0 = folder } }

    /// One that is there already must be the job's own, and private.
    private static func make(_ folder: URL) throws(JobError) {
        if mkdir(folder.path, folderMode) == 0 { return }
        let code = errno
        var info = stat()
        guard code == EEXIST, lstat(folder.path, &info) == 0,
            StagedFolder.isPrivate(info, volumeIgnoresOwnership: false)
        else { throw code == ENOSPC || code == EDQUOT ? .diskFull : .writeFailed(message) }
    }

    /// Removes the job's folder in the temporary folder with what is in it. None there is fine. The worker may have put
    /// a link there, which goes without what it leads to.
    public static func removeAway(for stagedFile: URL) throws(JobError) {
        do { try StagedFolder.remove(awayFolder(for: stagedFile)) } catch { throw .writeFailed(message) }
    }

    /// Named after the job's staging folder.
    public static func awayFolder(for stagedFile: URL) -> URL {
        let staging = stagedFile.deletingLastPathComponent().lastPathComponent
        return temporaryFolder.appending(path: folderPrefix + staging, directoryHint: .isDirectory)
    }

    /// The user's own, closed to others; asked of the system, since the app and its worker may have other
    /// environments.
    private static var temporaryFolder: URL { given.withLock { $0 } ?? ownTemporaryFolder }
    private static let given = Mutex<URL?>(nil)
    private static let ownTemporaryFolder: URL = {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let length = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count)
        guard length > 0, length <= buffer.count else { return FileManager.default.temporaryDirectory }
        return URL(fileURLWithFileSystemRepresentation: buffer, isDirectory: true, relativeTo: nil)
    }()

    private static func keepsPrivate(_ folder: URL) -> Bool {
        var volume = statfs()
        guard statfs(folder.path, &volume) == 0 else { return false }
        return volume.f_flags & UInt32(MNT_LOCAL) != 0 && volume.f_flags & UInt32(MNT_IGNORE_OWNERSHIP) == 0
    }

    private static func freeBytes(_ folder: URL) -> Int64? {
        var volume = statfs()
        guard statfs(folder.path, &volume) == 0 else { return nil }
        return Int64(clamping: volume.f_bavail) * Int64(volume.f_bsize)
    }
}
