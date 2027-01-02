import Darwin
import Foundation
import os

/// Names the cache that holds the prepared text model. macOS compiles the model for each program and OS build
/// (about 45 s) and keeps it in the program's own cache, for the sandboxed worker the one in its container. A file there
/// with a random name goes when that cache goes, and so tells the app that its warm-up record no longer holds.
public enum ModelStore {
    static let fileName = "text-model-store"
    private static let logger = Logger(subsystem: "app.zivlet.Zivlet", category: "scheduler")

    /// This program's own, made when there is none; nil when the cache can't be written.
    public static func current() -> UUID? {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first,
            let program = Bundle.main.bundleIdentifier
        else { return nil }
        return identifier(in: caches.appending(path: program, directoryHint: .isDirectory))
    }

    static func identifier(in folder: URL) -> UUID? {
        let file = folder.appending(path: fileName, directoryHint: .notDirectory)
        if let known = read(file) { return known }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try write(UUID(), to: file)
        } catch {
            logger.notice("The model cache was not named here: \((error as NSError).code, privacy: .public)")
        }
        return read(file)
    }

    /// It appears whole or not at all, and of workers that start together the first names the cache.
    private static func write(_ name: UUID, to file: URL) throws {
        let draft = file.appendingPathExtension(name.uuidString)
        try Data(name.uuidString.utf8).write(to: draft)
        guard renamex_np(draft.path, file.path, UInt32(RENAME_EXCL)) != 0 else { return }
        // Only a damaged one is replaced; a whole one is another worker's.
        if read(file) == nil { rename(draft.path, file.path) } else { unlink(draft.path) }
    }

    private static func read(_ file: URL) -> UUID? {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        return UUID(uuidString: text)
    }
}
