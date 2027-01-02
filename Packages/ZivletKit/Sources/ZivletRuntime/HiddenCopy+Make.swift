import Darwin
import Foundation
import ZivletEngineKit

extension HiddenCopy {
    /// What `copyfile`'s callback is told and tells.
    private final class Progress {
        let isStopped: () -> Bool
        /// The first error: `copyfile` itself only says that it was cancelled.
        var failure: (code: Int32, path: String?)?

        init(_ isStopped: @escaping () -> Bool) { self.isStopped = isStopped }
    }

    private static let step: copyfile_callback_t = { what, stage, _, source, _, context in
        let code = errno
        guard let context else { return COPYFILE_QUIT }
        let progress = Unmanaged<Progress>.fromOpaque(context).takeUnretainedValue()
        // To go on here would mean that the error does not count.
        guard stage != COPYFILE_ERR else {
            if progress.failure == nil { progress.failure = (code, source.map { String(cString: $0) }) }
            return COPYFILE_QUIT
        }
        guard !progress.isStopped() else {
            progress.failure = (ECANCELED, nil)
            return COPYFILE_QUIT
        }
        guard what == COPYFILE_RECURSE_FILE, stage == COPYFILE_START, let source else { return COPYFILE_CONTINUE }
        return StagedFolder.isCompanion(String(cString: source)) ? COPYFILE_SKIP : COPYFILE_CONTINUE
    }

    /// `copyfile` with metadata, recursion, no overwrite and links copied as links; nil when it worked. It
    /// writes an item's attributes itself, in a `._` file where the drive has no other place for them, so the `._` files
    /// beside the original's items are left out: copied as items, they would meet the ones just written (`EEXIST`). Once
    /// `isStopped`, it ends with `ECANCELED`, in the midst of a large file too.
    public static func make(
        _ copy: URL, of original: URL, isStopped: @escaping () -> Bool = { TransferGate.shared.isClosed }
    ) -> Failure? {
        let progress = Progress(isStopped)
        let state = copyfile_state_alloc()
        defer { copyfile_state_free(state) }
        let callback = unsafeBitCast(step, to: UnsafeRawPointer.self)
        let context = Unmanaged.passUnretained(progress).toOpaque()
        guard copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), callback) == 0,
            copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), context) == 0
        else { return Failure(code: errno) }
        let flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_EXCL | COPYFILE_NOFOLLOW)
        let result = withExtendedLifetime(progress) { copyfile(original.path, copy.path, state, flags) }
        let code = errno
        guard result != 0 else { return nil }
        let failure = progress.failure ?? (code, nil)
        return Failure(code: failure.code, fork: failure.code == EINVAL ? fork(failure.path) : nil)
    }

    /// FAT and exFAT drives refuse a resource fork with `EINVAL`.
    private static func fork(_ path: String?) -> String? {
        guard let path, getxattr(path, XATTR_RESOURCEFORK_NAME, nil, 0, 0, XATTR_NOFOLLOW) > 0 else { return nil }
        return (path as NSString).lastPathComponent
    }
}
