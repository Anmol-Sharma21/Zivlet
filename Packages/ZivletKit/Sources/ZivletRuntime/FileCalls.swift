import Darwin
import Foundation

/// The system calls that not every volume supports (network shares, FAT), replaceable in tests. Each answers 0 or the
/// errno.
struct FileCalls: Sendable {
    var clone: @Sendable (_ file: Int32, _ folder: Int32, _ name: String) -> Int32
    var setMode: @Sendable (_ file: Int32, _ mode: mode_t) -> Int32
    var setFlags: @Sendable (_ file: Int32, _ flags: UInt32) -> Int32
    var removeAttribute: @Sendable (_ file: Int32, _ name: String) -> Int32
    /// Brings a copy's bytes to the drive, which is where a share says that it could not write them.
    var sync: @Sendable (_ file: Int32) -> Int32
    var close: @Sendable (_ file: Int32) -> Int32
    /// Nil when the volume does not say.
    var freeBytes: @Sendable (_ folder: Int32) -> Int64?

    static let system = FileCalls(
        clone: { file, folder, name in
            code(fclonefileat(file, folder, name, UInt32(CLONE_NOFOLLOW | CLONE_NOOWNERCOPY)))
        },
        setMode: { code(fchmod($0, $1)) },
        setFlags: { code(fchflags($0, $1)) },
        removeAttribute: { code(fremovexattr($0, $1, 0)) },
        sync: { code(fsync($0)) },
        close: { code(Darwin.close($0)) },
        freeBytes: { folder in
            var volume = statfs()
            guard fstatfs(folder, &volume) == 0, volume.f_blocks > 0 else { return nil }
            let (bytes, overflowed) = Int64(clamping: volume.f_bavail).multipliedReportingOverflow(
                by: Int64(volume.f_bsize))
            return overflowed ? .max : bytes
        })

    static func isUnsupported(_ code: Int32) -> Bool { [ENOTSUP, EOPNOTSUPP, ENOSYS].contains(code) }

    private static func code(_ status: Int32) -> Int32 { status == 0 ? 0 : errno }
}
