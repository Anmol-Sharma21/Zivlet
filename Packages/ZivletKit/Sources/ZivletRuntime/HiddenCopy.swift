import Darwin
import Foundation
import ZivletCore
import ZivletEngineKit
import os

/// The unfinished copy of a file or folder, under a hidden name beside the place it was meant for.
public enum HiddenCopy {
    public struct Failure: Error, Equatable {
        public let code: Int32
        /// The name of the file whose resource fork the drive does not take.
        public let fork: String?

        public init(code: Int32, fork: String? = nil) {
            self.code = code
            self.fork = fork
        }

        init(_ error: JobError) {
            switch error {
            case .publishFailed(let code): self.init(code: code)
            case .diskFull: self.init(code: ENOSPC)
            default: self.init(code: EIO)
            }
        }
    }

    /// Writes placed copies to the drive for sure: nil when it did, else `errno`.
    public typealias Flush = @Sendable ([URL]) -> Int32?

    static let logger = Logger(subsystem: "app.zivlet.Zivlet", category: "actions")
    public static let prefix = ".zivlet-move-"

    /// A name in `folder` that nothing has.
    public static func newPlace(in folder: URL) -> URL {
        folder.appending(path: prefix + UUID().uuidString, directoryHint: .notDirectory)
    }

    /// Where it goes, named as the drive's other tools need it (`StoredName`).
    public static func place(_ url: URL) -> URL { StoredName.form(url) }

    /// An item by the name it was given, where its drive lists another.
    public static func named(_ url: URL) -> URL { StoredName.written(url) }

    /// Names its items in the same way; nil when it worked, else `errno`.
    public static func settle(_ copy: URL, like original: URL) -> Int32? {
        do {
            try StoredName.settle(copy, like: original)
            return nil
        } catch .publishFailed(let code) {
            return code
        } catch {
            return EIO
        }
    }

    public static let flush: Flush = { DriveSync().save($0) }

    /// The stamp of an item with everything in it, or what stopped the reading.
    public static func stamp(_ item: URL) throws(Failure) -> FileStamp {
        do {
            return try FileStamp.readPublished(item)
        } catch {
            throw Failure(error)
        }
    }

    /// The Finder's Locked: such an item can be neither renamed nor moved to the Trash.
    public static func isLocked(_ item: URL) -> Bool {
        var info = stat()
        return lstat(item.path, &info) == 0 && info.st_flags & locks != 0
    }

    private static let locks = UInt32(UF_IMMUTABLE | UF_APPEND)

    /// Runs `rename` with the copy unlocked, and locks it again under its new name: the Finder's Locked comes along with
    /// a copy, and a locked item cannot be renamed.
    public static func unlocked(_ copy: URL, _ rename: () -> Int32?) -> Int32? {
        let item = open(copy.path, O_EVTONLY | O_SYMLINK | O_NONBLOCK | O_CLOEXEC)
        guard item >= 0 else { return rename() }
        defer { close(item) }
        var info = stat()
        guard fstat(item, &info) == 0, info.st_flags & locks != 0 else { return rename() }
        guard fchflags(item, info.st_flags & ~locks) == 0 else { return errno }
        let code = rename()
        if fchflags(item, info.st_flags) != 0 { logger.error("A copy is not locked again: \(errno, privacy: .public)") }
        return code
    }

    /// Removes it with everything in it, whatever flags came along from the original. Already gone is fine.
    public static func remove(_ copy: URL) throws(JobError) { try StagedTree.removeCopy(copy) }
}
