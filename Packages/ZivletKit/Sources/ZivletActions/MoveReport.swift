import Darwin
import Foundation
import ZivletRuntime

/// An item that now lives at `target`; `stamp` (read right after the move) lets Undo check it is unchanged.
nonisolated public struct MovedItem: Sendable, Equatable {
    public let source: URL
    public let target: URL
    public let stamp: FileStamp?
    /// The permissions it had, when the drive it is on now keeps none.
    public let modes: SavedModes?

    public init(source: URL, target: URL, stamp: FileStamp?, modes: SavedModes? = nil) {
        self.source = source
        self.target = target
        self.stamp = stamp
        self.modes = modes
    }
}

/// One item that was not moved, and why.
nonisolated public struct MoveFailure: Sendable, Equatable {
    public enum Reason: Error, Sendable, Equatable {
        /// The same-volume rename failed with `errno` (other than a name collision).
        case moveFailed(errno: Int32)
        /// Copying to the other volume failed with `errno`; nothing is left behind there.
        case copyFailed(errno: Int32)
        /// The copy's size or item count differed from the original; the copy was removed.
        case verifyFailed
        /// The copy is in place but the Trash refused the original, so both exist.
        case originalKept
        /// The same, because the drive did not confirm that it saved the copy.
        case notSaved
        /// The same, because someone changed the original while it was copied.
        case changedMeanwhile
        /// The original could not be read again after the copy, so both exist.
        case originalUnreadable(errno: Int32)
        /// The copy was gone before the original could go to the Trash, which is where it was.
        case copyGone
        /// Something in the item cannot be read, so it was not copied.
        case unreadable(errno: Int32)
        /// The Finder's Locked: the Trash takes no such original, so it was not copied.
        case locked
        /// The drive takes no resource forks, and the file of that name has one; nothing is left behind there.
        case resourceFork(String)
        /// Every candidate name in the destination was taken by the time of the move.
        case noFreeName
        /// It failed for that reason, and the hidden copy in the destination could not be removed.
        indirect case copyLeft(URL, after: Reason)
    }

    public let url: URL
    public let reason: Reason

    public init(url: URL, reason: Reason) {
        self.url = url
        self.reason = reason
    }

    /// One line for the result card, naming the item.
    public var userMessage: String { userMessage(for: .move) }

    /// The line in the words of the action that ran: Copy to… never moves anything.
    public func userMessage(for mode: MovePlan.Mode) -> String {
        let name = "“\(url.lastPathComponent)”"
        if case .copyLeft(let copy, let first) = reason {
            return MoveFailure(url: url, reason: first).userMessage(for: mode)
                + " A hidden copy couldn't be removed: \((copy.path as NSString).abbreviatingWithTildeInPath)"
        }
        if case .resourceFork(let file) = reason {
            let subject = file == url.lastPathComponent ? "it" : "“\(file)” in it"
            return "\(name) wasn't \(mode == .copy ? "copied" : "moved"): \(subject) has a resource fork, "
                + "and this drive can't store one."
        }
        switch (reason, mode) {
        case (.moveFailed(let code), .copy): return "\(name) couldn't be copied there (error \(code))."
        case (.verifyFailed, .copy): return "\(name) wasn't copied: the copy didn't match the original."
        default: return moveMessage(name)
        }
    }

    private func moveMessage(_ name: String) -> String {
        switch reason {
        case .moveFailed(let code): return "\(name) couldn't be moved there (error \(code))."
        case .copyFailed(let code): return "\(name) couldn't be copied there (error \(code))."
        case .verifyFailed: return "\(name) wasn't moved: the copy didn't match the original."
        case .originalKept: return "\(name) was copied, but the original couldn't be moved to the Trash."
        case .notSaved: return "\(name) was copied, but the original stays: the drive reported an error while saving."
        case .originalUnreadable(let code):
            return "\(name) was copied, but the original stays: it couldn't be read again (error \(code))."
        case .unreadable(ENAMETOOLONG): return "\(name) wasn't moved: its folders are nested too deep."
        case .unreadable(let code):
            return "\(name) wasn't moved: something in it couldn't be read (error \(code))."
        case .copyGone: return "\(name) wasn't moved: its copy was gone before the original could go to the Trash."
        case .locked:
            return "\(name) wasn't moved: it is locked. Unlock it in the Finder's Get Info window first."
        case .changedMeanwhile:
            return "\(name) changed while it was being copied, so the original stays and has the newer changes."
        case .resourceFork: return userMessage
        case .copyLeft(_, let first): return MoveFailure(url: url, reason: first).moveMessage(name)
        case .noFreeName: return "Every name for \(name) is already taken in that folder."
        }
    }
}

nonisolated public struct MoveReport: Sendable, Equatable {
    public let moved: [MovedItem]
    public let failures: [MoveFailure]
    public let skipped: [MoveSkip]
    /// The items whose step had not started when the run was cancelled; they are where they were.
    public let cancelled: [URL]

    public init(moved: [MovedItem], failures: [MoveFailure], skipped: [MoveSkip], cancelled: [URL] = []) {
        self.moved = moved
        self.failures = failures
        self.skipped = skipped
        self.cancelled = cancelled
    }
}

/// A POSIX error from a file operation.
nonisolated public struct MoveIOError: Error, Sendable, Equatable {
    public let code: Int32
    /// `HiddenCopy.Failure.fork`.
    public let fork: String?

    public init(code: Int32, fork: String? = nil) {
        self.code = code
        self.fork = fork
    }
}
