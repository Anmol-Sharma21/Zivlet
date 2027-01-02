import Darwin
import Foundation
import ZivletCore

/// The ends of a file, and its whole size.
public struct ProbeBytes: Sendable, Equatable {
    public let head: [UInt8]
    public let tail: [UInt8]
    public let size: Int64

    public init(head: [UInt8], tail: [UInt8], size: Int64) {
        self.head = head
        self.tail = tail
        self.size = size
    }
}

/// How the label probe touches files; tests replace it to see every touch.
public protocol ProbeFileReading: Sendable {
    /// Nil when the file cannot be looked at. Does not open it.
    func facts(of url: URL) -> ProbeFacts?
    func read(_ url: URL, head: Int, tail: Int) -> ProbeBytes?
}

/// Reads the ends of files the policy allows. The path was judged by its text, so a link anywhere in it is refused:
/// it could lead to a place the policy would not allow. The kernel is told not to download anything meanwhile.
public struct SystemProbeReader: ProbeFileReading {
    private let home: URL

    public init(home: URL) { self.home = home }

    public func facts(of url: URL) -> ProbeFacts? {
        Self.withoutFetching { look(at: url)?.facts } ?? nil
    }

    /// Nil as well when more than the budget is asked for, or the file is not one the policy allows.
    public func read(_ url: URL, head: Int, tail: Int) -> ProbeBytes? {
        guard head >= 0, tail >= 0, head <= EncryptionHint.byteBudget - tail else { return nil }
        return Self.withoutFetching { readEnds(of: url, head: head, tail: tail) } ?? nil
    }

    /// Runs `body` while a read of a file whose contents are in the cloud fails on this thread, instead of
    /// downloading them. Nil when the kernel does not take the setting: then nothing may be read.
    static func withoutFetching<T>(_ body: () -> T) -> T? {
        let type = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
        let before = getiopolicy_np(type, IOPOL_SCOPE_THREAD)
        guard before >= 0, setiopolicy_np(type, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF) == 0
        else { return nil }
        defer { _ = setiopolicy_np(type, IOPOL_SCOPE_THREAD, before) }
        return body()
    }

    private func look(at url: URL) -> (facts: ProbeFacts, status: stat)? {
        // Before anything asks the path: below a share whose server is gone, an answer may never come.
        guard MountTable.current()?.isOnLocalVolume(of: home, url) == true else { return nil }
        var file = stat()
        var homeFolder = stat()
        var volume = statfs()
        guard fstatat(AT_FDCWD, url.path, &file, AT_SYMLINK_NOFOLLOW_ANY) == 0, stat(home.path, &homeFolder) == 0,
            statfs(home.path, &volume) == 0
        else { return nil }
        let isOnHomeVolume = file.st_dev == homeFolder.st_dev
        let isDataless = file.st_flags & UInt32(SF_DATALESS) != 0
        let facts = ProbeFacts(
            isRegularFile: file.st_mode & S_IFMT == S_IFREG, isOnHomeVolume: isOnHomeVolume,
            isLocalVolume: isOnHomeVolume && volume.f_flags & UInt32(MNT_LOCAL) != 0, isDataless: isDataless,
            isUbiquitous: isDataless || FileManager.default.isUbiquitousItem(at: url), size: file.st_size)
        return (facts, file)
    }

    private func readEnds(of url: URL, head: Int, tail: Int) -> ProbeBytes? {
        guard let (facts, seen) = look(at: url), PreDropProbePolicy.allows(facts) else { return nil }
        let descriptor = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var opened = stat()
        guard fstat(descriptor, &opened) == 0, opened.st_dev == seen.st_dev, opened.st_ino == seen.st_ino,
            opened.st_flags & UInt32(SF_DATALESS) == 0
        else { return nil }
        let size = Int(opened.st_size)
        let headCount = min(head, size)
        let tailCount = min(tail, size)
        guard let headBytes = Self.bytes(descriptor, at: 0, count: headCount),
            let tailBytes = Self.bytes(descriptor, at: size - tailCount, count: tailCount)
        else { return nil }
        return ProbeBytes(head: headBytes, tail: tailBytes, size: opened.st_size)
    }

    /// Exactly `count` bytes, or nil: a file that shrank meanwhile has no hint.
    private static func bytes(_ descriptor: Int32, at offset: Int, count: Int) -> [UInt8]? {
        guard count > 0 else { return [] }
        var buffer = [UInt8](repeating: 0, count: count)
        let read = pread(descriptor, &buffer, count, off_t(offset))
        return read == count ? buffer : nil
    }
}
