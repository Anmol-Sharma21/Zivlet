import Darwin
import Foundation
import Synchronization
import ZivletCore
import os

/// A private folder in the user's own temporary folder, made when it is first needed and removed when the command
/// ends. Its name says which process it belongs to, so that one left by a crash can be told from one in use. It holds
/// copies of files whose names the runtime refuses, and the staging of `zivlet info`.
final class ScratchFolder: Sendable {
    private static let logger = Logger(subsystem: "app.zivlet.Zivlet", category: "scheduler")
    private static let prefix = "zivlet-cli-"
    private let folder = Mutex<URL?>(nil)
    private let parent: URL
    private let owner: pid_t

    init(parent: URL = ScratchFolder.standardParent, owner: pid_t = getpid()) {
        (self.parent, self.owner) = (parent, owner)
    }

    static var standardParent: URL { FileManager.default.temporaryDirectory.resolvingSymlinksInPath() }

    /// Removes what crashed or killed tools left: this user's folders whose process is gone.
    static func sweep(in parent: URL = standardParent) {
        removeAll(in: parent) { owner in kill(owner, 0) != 0 && errno == ESRCH }
    }

    /// For a process that must end now.
    static func removeOwn(in parent: URL = standardParent) {
        removeAll(in: parent) { $0 == getpid() }
    }

    private static func removeAll(in parent: URL, where isWanted: (pid_t) -> Bool) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? []
        for name in names where name.hasPrefix(prefix) {
            let parts = name.dropFirst(prefix.count).split(separator: "-", maxSplits: 1)
            guard parts.count == 2, UUID(uuidString: String(parts[1])) != nil, let owner = pid_t(parts[0]), owner > 0,
                isWanted(owner)
            else { continue }
            let folder = parent.appending(path: name, directoryHint: .isDirectory)
            var info = stat()
            guard lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid() else {
                continue
            }
            delete(folder)
        }
    }

    private static func delete(_ folder: URL) {
        do {
            try FileManager.default.removeItem(at: folder)
        } catch {
            logger.error("Scratch folder not removed: \((error as NSError).code, privacy: .public)")
        }
    }

    func url() throws(JobError) -> URL {
        let made = folder.withLock { folder -> URL? in
            if let folder { return folder }
            let new = parent.appending(
                path: Self.prefix + "\(owner)-" + UUID().uuidString, directoryHint: .isDirectory)
            guard mkdir(new.path, 0o700) == 0 else { return nil }
            folder = new
            return new
        }
        guard let made else { throw .writeFailed("The temporary folder could not be made.") }
        return made
    }

    func remove() {
        folder.withLock { folder in
            if let made = folder { Self.delete(made) }
            folder = nil
        }
    }
}
