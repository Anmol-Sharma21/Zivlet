import Darwin
import Foundation
import ZivletCore
import ZivletEngineKit

/// What an output's file carries besides its bytes: an ordinary file's mode and the input's quarantine. Whatever its
/// writer set goes: Finder's flags, "open with", "where from", access lists.
struct OutputAttributes: Sendable {
    /// Where the file came from decides what its writer can have set.
    enum Origin {
        /// Made by the app, byte by byte.
        case fresh
        /// The writer's attributes came with the clone, its access list did not.
        case cloned
        /// The writer's own file.
        case moved
    }

    static let fileMode: mode_t = 0o644 & ~userMask
    static let folderMode: mode_t = 0o755 & ~userMask
    private static let keptBits: mode_t = 0o755
    private static let ownerFileBits: mode_t = 0o600
    private static let ownerFolderBits: mode_t = 0o700
    private static let writable: mode_t = 0o600
    private static let programBits: mode_t = 0o7111
    /// macOS's own note of which app made a file; it can't be removed and says nothing of the worker's.
    private static let systemAttribute = "com.apple.provenance"

    /// Read by setting it; the strict one in between can only make another thread's new file more private.
    private static let userMask: mode_t = {
        let mask = umask(0o077)
        umask(mask)
        return mask
    }()

    let quarantine: Data?
    let calls: FileCalls

    /// An extracted item's mode, by the rule its engine has (`ArchiveEntryPolicy`), whatever a worker set: a script stays
    /// one and a private file private. The owner can always read, change and delete it, nobody else can change it, and
    /// setuid, setgid and sticky never survive.
    static func keptMode(_ info: stat) -> mode_t {
        let owner = info.st_mode & S_IFMT == S_IFDIR ? ownerFolderBits : ownerFileBits
        return (info.st_mode & keptBits | owner) & ~userMask
    }

    func settle(_ file: Int32, from origin: Origin, mode: mode_t) throws(JobError) {
        if origin != .fresh { try reset(file, stripsAccessList: origin == .moved) }
        if let quarantine {
            let status = quarantine.withUnsafeBytes {
                fsetxattr(file, Publisher.quarantineName, $0.baseAddress, $0.count, 0, 0)
            }
            guard status == 0 else { throw .publishFailed(errno: errno) }
        }
        try setMode(mode, of: file, from: origin)
    }

    /// Now: the writer could have set any date, and only an archive's items have one to keep.
    func setDatesToNow(of file: Int32) throws(JobError) {
        guard futimens(file, nil) == 0 || FileCalls.isUnsupported(errno) else { throw .publishFailed(errno: errno) }
        var list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        list.commonattr = attrgroup_t(ATTR_CMN_CRTIME)
        var now = timespec()
        clock_gettime(CLOCK_REALTIME, &now)
        let status = fsetattrlist(file, &list, &now, MemoryLayout<timespec>.size, 0)
        guard status == 0 || FileCalls.isUnsupported(errno) || errno == EINVAL else {
            throw .publishFailed(errno: errno)
        }
    }

    private func reset(_ file: Int32, stripsAccessList: Bool) throws(JobError) {
        let before = try Self.status(of: file)
        if before.st_flags != 0 {
            let code = calls.setFlags(file, 0)
            guard code == 0 || FileCalls.isUnsupported(code) else { throw .publishFailed(errno: code) }
        }
        if stripsAccessList { try Self.removeAccessList(of: file) }
        _ = calls.setMode(file, Self.writable)  // Attributes of a read-only file can't be removed.
        for name in try Self.names(on: file) where name != Self.systemAttribute {
            let code = calls.removeAttribute(file, name)
            guard code == 0 || code == ENOATTR else { throw .publishFailed(errno: code) }
        }
        // Without its attributes a compressed file, which no engine makes, is another file.
        guard try Self.status(of: file).st_size == before.st_size else {
            throw .verificationFailed(StagedFile.replacedMessage)
        }
    }

    /// A volume that can't set a mode didn't let the writer set one either. The app's own file needs none.
    private func setMode(_ mode: mode_t, of file: Int32, from origin: Origin) throws(JobError) {
        let code = calls.setMode(file, mode)
        guard code != 0, origin != .fresh, !FileCalls.isUnsupported(code) else { return }
        guard try Self.status(of: file).st_mode & Self.programBits == 0 else { throw .publishFailed(errno: code) }
    }

    private static func removeAccessList(of file: Int32) throws(JobError) {
        guard let list = acl_get_fd_np(file, ACL_TYPE_EXTENDED) else { return }
        acl_free(UnsafeMutableRawPointer(list))
        guard let none = acl_init(0) else { throw .publishFailed(errno: errno) }
        defer { acl_free(UnsafeMutableRawPointer(none)) }
        guard acl_set_fd_np(file, none, ACL_TYPE_EXTENDED) == 0 else { throw .publishFailed(errno: errno) }
    }

    /// None on a volume that has none.
    static func names(on file: Int32) throws(JobError) -> [String] {
        let size = flistxattr(file, nil, 0, 0)
        if size < 0, FileCalls.isUnsupported(errno) { return [] }
        guard size >= 0 else { throw .publishFailed(errno: errno) }
        var bytes = [CChar](repeating: 0, count: size)
        let read = flistxattr(file, &bytes, size, 0)
        guard read >= 0 else { throw .publishFailed(errno: errno) }
        return bytes.prefix(read).split(separator: 0).map {
            String(decoding: $0.map(UInt8.init(bitPattern:)), as: UTF8.self)
        }
    }

    static func status(of file: Int32) throws(JobError) -> stat {
        var info = stat()
        guard fstat(file, &info) == 0 else { throw .publishFailed(errno: errno) }
        return info
    }
}
