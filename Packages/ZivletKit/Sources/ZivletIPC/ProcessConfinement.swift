import Darwin
import Foundation
import Security

/// What the worker and the grants helper check and do to themselves before they serve anything.
public enum ProcessConfinement {
    private static let entitlement = "com.apple.security.app-sandbox"

    /// The running code is signed for the App Sandbox, and the kernel refuses it a write to the real home folder. Both
    /// are asked: a signature says what should be, the refusal what is.
    public static var isSandboxed: Bool {
        hasEntitlement && !canWrite(realHome)
    }

    /// From here on this process starts no other one. The limit can't be raised again without root.
    public static func forbidNewProcesses() -> Bool {
        var none = rlimit(rlim_cur: 0, rlim_max: 0)
        return setrlimit(RLIMIT_NPROC, &none) == 0
    }

    private static var hasEntitlement: Bool {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        return SecTaskCopyValueForEntitlement(task, entitlement as CFString, nil) as? Bool == true
    }

    /// A sandboxed process is told its container is its home; the user database still names the real one.
    public static var realHome: String {
        guard let user = getpwuid(getuid()), let folder = user.pointee.pw_dir else { return "/Users" }
        return String(cString: folder)
    }

    static func canWrite(_ path: String) -> Bool { access(path, W_OK) == 0 }
}
