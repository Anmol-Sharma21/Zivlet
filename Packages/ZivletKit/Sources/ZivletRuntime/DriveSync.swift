import Darwin
import Foundation
import ZivletCore
import ZivletEngineKit

/// Makes sure that what was written is on the drive, as far as the drive knows a way: the whole volume with the drive's
/// own cache in one step, as a folder may hold very many files; or without that cache; or item by item. Some network
/// drives refuse all three. What was copied there is then taken as saved, and the original can still be taken out of
/// the Trash.
struct DriveSync: Sendable {
    private static let unsupported: Set<Int32> = [ENOTSUP, EOPNOTSUPP, ENOTTY, EPERM, EINVAL, ENOSYS]

    /// Both give nil when it worked, else `errno`.
    var volume: @Sendable (_ folder: String, _ flags: Int32) -> Int32? = { folder, flags in
        sync_volume_np(folder, flags) == 0 ? nil : errno
    }
    var item: @Sendable (_ path: String) -> Int32? = { saveItem($0) }

    static func saveItem(_ path: String) -> Int32? {
        let opened = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard opened >= 0 else { return errno }
        defer { close(opened) }
        return fsync(opened) == 0 ? nil : errno
    }

    /// Nil when nothing says that `places` are not saved, else `errno`. A volume is asked by the folder they are in: a
    /// link's own path leads elsewhere.
    func save(_ places: [URL]) -> Int32? {
        var volumes: [dev_t: [URL]] = [:]
        for place in places {
            var info = stat()
            guard stat(Self.folder(of: place), &info) == 0 else { return errno }
            volumes[info.st_dev, default: []].append(place)
        }
        for places in volumes.values {
            if let code = saveVolume(of: places) { return code }
        }
        return nil
    }

    private static func folder(of place: URL) -> String { place.deletingLastPathComponent().path }

    private func saveVolume(of places: [URL]) -> Int32? {
        guard let first = places.first else { return nil }
        for way in [SYNC_VOLUME_FULLSYNC | SYNC_VOLUME_WAIT, SYNC_VOLUME_WAIT] {
            guard let code = volume(Self.folder(of: first), way) else { return nil }
            guard Self.unsupported.contains(code) else { return code }
        }
        for place in places {
            if let code = saveItems(of: place) { return code }
        }
        for folder in Set(places.map(Self.folder)) {
            if let code = refusal(folder) { return code }
        }
        return nil
    }

    /// Links are saved with the folder they are in.
    private func saveItems(of place: URL) -> Int32? {
        var info = stat()
        guard lstat(place.path, &info) == 0 else { return errno }
        if info.st_mode & S_IFMT == S_IFLNK { return nil }
        var paths = [place.path]
        if info.st_mode & S_IFMT == S_IFDIR {
            do {
                try StagedTree.visit(place) { path, _, info in
                    if info.st_mode & S_IFMT != S_IFLNK { paths.append(place.path + "/" + path) }
                }
            } catch {
                return HiddenCopy.Failure(error).code
            }
        }
        return paths.lazy.compactMap(refusal).first
    }

    private func refusal(_ path: String) -> Int32? {
        item(path).flatMap { Self.unsupported.contains($0) ? nil : $0 }
    }
}
