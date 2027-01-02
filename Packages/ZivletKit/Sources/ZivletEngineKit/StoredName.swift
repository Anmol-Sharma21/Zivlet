import Darwin
import Foundation

/// Names on FAT and exFAT drives, which keep a name as it was written but list it decomposed ("e" and an accent instead of
/// "é"). Another form than the stored one then finds the file, and yet exFAT answers `ENOENT` when it is to be removed by
/// it, and both when it is to be renamed. So Zivlet removes and renames by the stored name, and takes an `ENOENT` for
/// "already gone" only when the file cannot be found either.
///
/// What Zivlet makes there is named decomposed, as Foundation's own files are. Other tools use the name they were listed,
/// so this is the form that `rm`, the Finder's Trash and FileManager can handle. It is also the only safe one: a Hindi
/// letter with a dot as one character (U+0958 to U+095F) is listed as two, and the driver does not find the file by these
/// when FAT holds it, nor on either drive when a vowel sign follows, as in "film". Who goes by the listing can then not open or remove it. Of
/// the decomposed form the driver lists those two marks swapped (`written`): found, but on exFAT `rm` cannot remove it.
public enum StoredName {
    private static let drives: Set<String> = ["exfat", "msdos"]

    /// `name` in the form in which to make it in an opened folder.
    public static func form(_ name: String, in folder: Int32) -> String {
        guard !isASCII(name), decomposes(folder) else { return name }
        return decomposed(name)
    }

    /// The same for the last part of a path. A folder that cannot be opened makes the next step fail, not this one.
    public static func form(_ url: URL) -> URL {
        let name = url.lastPathComponent
        guard !isASCII(name) else { return url }
        let parent = url.deletingLastPathComponent()
        let folder = open(parent.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard folder >= 0 else { return url }
        defer { close(folder) }
        guard decomposes(folder) else { return url }
        return parent.appending(
            path: decomposed(name), directoryHint: url.hasDirectoryPath ? .isDirectory : .notDirectory)
    }

    /// The name that the entry `name` of an opened folder was given, for making or comparing another one. These drives list
    /// some marks in an order of their own: of the Hindi "fi" in "film", first the vowel sign and then the dot, which is
    /// another text. The opened file knows the name as it is stored. Only the order is taken from there: the name stays
    /// decomposed, and an entry that was swapped for another meanwhile does not bring in a name of its own.
    public static func written(_ name: String, in folder: Int32) -> String {
        guard !isASCII(name), decomposes(folder), case .success(let found?) = stored(name, in: folder, false),
            case let given = decomposed(found),
            given.unicodeScalars.sorted() == decomposed(name).unicodeScalars.sorted()
        else { return name }
        return given
    }

    /// The same for the last part of a path.
    public static func written(_ url: URL) -> URL {
        let name = url.lastPathComponent
        guard !isASCII(name) else { return url }
        let parent = url.deletingLastPathComponent()
        let folder = open(parent.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard folder >= 0 else { return url }
        defer { close(folder) }
        let given = written(name, in: folder)
        guard given != name else { return url }
        return parent.appending(path: given, directoryHint: url.hasDirectoryPath ? .isDirectory : .notDirectory)
    }

    /// Whether the drive of an opened file or folder lists names decomposed but does not take them so everywhere.
    public static func decomposes(_ file: Int32) -> Bool {
        var volume = statfs()
        guard fstatfs(file, &volume) == 0 else { return false }
        return drives.contains(
            withUnsafeBytes(of: volume.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) })
    }

    /// `unlinkat` for a name in any form: 0, or `errno`. `ENOENT` means that nothing of that name can be found.
    public static func unlink(_ path: String, in folder: Int32, flags: Int32 = 0) -> Int32 {
        guard unlinkat(folder, path, flags) != 0 else { return 0 }
        guard errno == ENOENT, !isASCII(path) else { return errno }
        let followsParents = flags & AT_SYMLINK_NOFOLLOW_ANY == 0
        var info = stat()
        guard fstatat(folder, path, &info, followsParents ? AT_SYMLINK_NOFOLLOW : AT_SYMLINK_NOFOLLOW_ANY) == 0 else {
            return errno
        }
        let composed = (path as NSString).lastPathComponent.precomposedStringWithCanonicalMapping
        let names = [(try? stored(path, in: folder, followsParents).get()) ?? nil, composed].compactMap(\.self)
        for name in names {
            if unlinkat(folder, sibling(name, of: path), flags) == 0 { return 0 }
            guard errno == ENOENT else { return errno }
        }
        return EILSEQ  // It is there, and the drive takes none of its names.
    }

    /// `renameatx_np` for a name in any form: nil when it worked, else `errno`. Only the stored name is tried: by another
    /// form FAT answers `ENOENT`, and so does exFAT for some, which then lists the file twice, under both names.
    public static func rename(
        _ path: String, in folder: Int32, to target: String, in other: Int32, flags: UInt32 = 0
    ) -> Int32? {
        var source = path
        if !isASCII(path) {
            switch stored(path, in: folder, true) {
            case .success(let name): source = name.map { sibling($0, of: path) } ?? path
            case .failure(let error) where error.code == .ENOENT: return ENOENT
            case .failure: break  // It may not be opened, as a private file: then the call itself says.
            }
        }
        return renameatx_np(folder, source, other, target, flags) == 0 ? nil : errno
    }

    private static func sibling(_ name: String, of path: String) -> String {
        let parent = (path as NSString).deletingLastPathComponent
        return parent.isEmpty ? name : (parent as NSString).appendingPathComponent(name)
    }

    /// The last part of a path as the drive stores it; nil on a drive that takes every form, and a failure when the file
    /// cannot be found by the name given. Only the last part matters: the folders above it are only looked up, for which
    /// the drive takes the listed form too. `followsParents`: whether links among them may be followed, as in `/var/…`;
    /// the last part never is.
    private static func stored(
        _ path: String, in folder: Int32, _ followsParents: Bool
    ) -> Result<String?, POSIXError> {
        // `O_SYMLINK` opens a link itself; these drives keep links as well.
        let file = openat(
            folder, path, O_EVTONLY | O_SYMLINK | O_NONBLOCK | O_CLOEXEC | (followsParents ? 0 : O_NOFOLLOW_ANY))
        guard file >= 0 else { return .failure(POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)) }
        defer { close(file) }
        guard decomposes(file) else { return .success(nil) }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(file, F_GETPATH, &buffer) == 0 else {
            return .failure(POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO))
        }
        let whole = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return .success((whole as NSString).lastPathComponent)
    }

    private static func isASCII(_ text: String) -> Bool { text.utf8.allSatisfy { $0 < 0x80 } }

    private static func decomposed(_ name: String) -> String {
        String(cString: FileManager.default.fileSystemRepresentation(withPath: name))
    }
}
