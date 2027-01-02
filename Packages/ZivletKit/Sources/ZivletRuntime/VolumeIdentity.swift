import Darwin
import Foundation

/// Which volume a folder is on. A path does not say: another drive can be mounted where the first one was, and a
/// mount folder can stay behind when its drive is gone.
enum VolumeIdentity {
    private struct Answer {
        var length: UInt32 = 0
        var uuid: uuid_t = UUID_NULL
    }

    /// Whether the drive that `item` was on is not connected.
    static func isAway(_ item: URL, from volume: UUID?) -> Bool { volume != nil && holding(item) != volume }

    /// The same for the volume an item is on, or would be on: a folder above it that is there says so.
    static func holding(_ item: URL) -> UUID? {
        var folder = item.deletingLastPathComponent()
        while access(folder.path, F_OK) != 0, folder.path != "/" { folder = folder.deletingLastPathComponent() }
        return of(folder)
    }

    /// The volume's UUID; nil when nothing is there or the volume has none, as on many network shares.
    static func of(_ folder: URL) -> UUID? {
        var wanted = attrlist()
        wanted.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        wanted.volattr = attrgroup_t(ATTR_VOL_INFO) | attrgroup_t(ATTR_VOL_UUID)
        // A volume is asked by its mount point.
        var volume = statfs()
        guard statfs(folder.path, &volume) == 0 else { return nil }
        var answer = Answer()
        let size = MemoryLayout<Answer>.size
        let code = getattrlist(&volume.f_mntonname.0, &wanted, &answer, size, 0)
        guard code == 0, answer.length >= size else { return nil }
        let uuid = UUID(uuid: answer.uuid)
        return uuid == UUID(uuid: UUID_NULL) ? nil : uuid
    }
}
