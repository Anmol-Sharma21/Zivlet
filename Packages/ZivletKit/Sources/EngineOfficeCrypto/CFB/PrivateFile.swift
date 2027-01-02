import Foundation

/// A file in the job's own staging folder, which no one but Zivlet writes. Only such a file is mapped: the
/// user's file could be shortened under the mapping, or changed between the HMAC pass and the decryption.
struct PrivateFile: Sendable {
    let url: URL
    /// Whether the volume cloned it, so it is of one moment.
    let isClone: Bool

    private init(_ url: URL, isClone: Bool = false) { (self.url, self.isClone) = (url, isClone) }

    /// A file Zivlet wrote itself, its staged output for example. Never one the user chose.
    static func own(_ url: URL) -> PrivateFile { PrivateFile(url) }

    /// How much one step copies, and how often a cancel is looked for, when the volume cannot clone.
    private static let pieceBytes = 1_048_576
    private static let mode: mode_t = 0o600
    /// FAT keeps a file's times in steps of two seconds; a file changed this recently may change again unseen.
    private static let recentSeconds = 10

    /// Copies the user's file to `target`, where nothing may be yet: an APFS clone, which takes no time and no space
    /// and is of one moment, or, from another volume, its bytes. Only this user can read the copy. After a failure
    /// there is none. `clones` is for the tests.
    static func copy(
        of source: URL, to target: URL, limit: Int, clones: Bool = true, isCancelled: () -> Bool
    ) throws(CFBError) -> PrivateFile {
        let (handle, info) = try FileBytes.open(source)
        guard info.st_size <= limit else { throw .tooLarge }
        if clones, fclonefileat(handle.fileDescriptor, AT_FDCWD, target.path, UInt32(CLONE_NOOWNERCOPY)) == 0 {
            let copy = PrivateFile(target, isClone: true)
            try copy.orRemove { () throws(CFBError) in try copy.close(limit: limit) }
            return copy
        }
        let copy = PrivateFile(target)
        let output = try copy.create()
        try copy.orRemove { () throws(CFBError) in
            try write(handle, info, to: output, isCancelled: isCancelled)
            if isRecent(info) { try copy.compare(with: handle, count: Int(info.st_size), isCancelled: isCancelled) }
        }
        return copy
    }

    /// Removes the file. Already gone is fine.
    func remove() throws(CFBError) {
        guard unlink(url.path) == 0 || errno == ENOENT else { throw .unwritable }
    }

    /// The file's bytes, mapped so they take no heap; a file over `limit` is refused before it is mapped.
    func mapped(limit: Int) throws(CFBError) -> Data {
        guard try FileBytes.open(url).info.st_size <= limit else { throw .tooLarge }
        guard let bytes = try? Data(contentsOf: url, options: .alwaysMapped) else { throw .unreadable }
        guard bytes.count <= limit else { throw .tooLarge }
        return bytes
    }

    private func orRemove(_ body: () throws(CFBError) -> Void) throws(CFBError) {
        do {
            try body()
        } catch {
            unlink(url.path)
            throw error
        }
    }

    /// A clone has its source's mode and flags. Without the locked flag it can be removed again; the other flags stay,
    /// since one of them says that the file system compressed the bytes.
    private func close(limit: Int) throws(CFBError) {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw .unwritable }
        let locks = UInt32(UF_IMMUTABLE | UF_APPEND)
        if info.st_flags & locks != 0, lchflags(url.path, info.st_flags & ~locks) != 0 { throw .unwritable }
        guard lchmod(url.path, Self.mode) == 0 else { throw .unwritable }
        guard info.st_size <= limit else { throw .tooLarge }
    }

    private func create() throws(CFBError) -> FileHandle {
        let descriptor = Foundation.open(url.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, Self.mode)
        guard descriptor >= 0 else { throw CFBError.writing(errno) }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    /// Copies the bytes `info` counts, and refuses them when the file changed meanwhile.
    private static func write(
        _ source: FileHandle, _ info: stat, to target: FileHandle, isCancelled: () -> Bool
    ) throws(CFBError) {
        let output = FileOutput(target)
        let size = Int(info.st_size)
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: pieceBytes, alignment: 16)
        defer {
            _ = memset_s(buffer.baseAddress, buffer.count, 0, buffer.count)
            buffer.deallocate()
        }
        for start in stride(from: 0, to: size, by: pieceBytes) {
            guard !isCancelled() else { throw .cancelled }
            let piece = UnsafeMutableRawBufferPointer(rebasing: buffer[0..<min(pieceBytes, size - start)])
            guard FileBytes.fill(piece, from: source, at: start) == piece.count else { throw .unreadable }
            try output.write(UnsafeRawBufferPointer(piece), at: start)
        }
        var now = stat()
        guard fstat(source.fileDescriptor, &now) == 0, isSame(info, now) else { throw .unreadable }
    }

    /// Also true of a time to come, which says nothing.
    private static func isRecent(_ info: stat) -> Bool { time(nil) - info.st_mtimespec.tv_sec < recentSeconds }

    /// Reads the source once more. When all of it is still what was copied, the copy is what the source held at the
    /// moment the copying ended; a file rewritten meanwhile, which its times may not show, differs somewhere.
    private func compare(
        with source: FileHandle, count: Int, isCancelled: () -> Bool
    ) throws(CFBError) {
        let copy = try FileBytes.open(url).handle
        let (one, other) = (SecureBytes(count: Self.pieceBytes), SecureBytes(count: Self.pieceBytes))
        for start in stride(from: 0, to: count, by: Self.pieceBytes) {
            guard !isCancelled() else { throw .cancelled }
            let size = min(Self.pieceBytes, count - start)
            let isSame = one.withMutableBytes { one in
                other.withMutableBytes { other in
                    FileBytes.fill(UnsafeMutableRawBufferPointer(rebasing: one[0..<size]), from: source, at: start)
                        == size
                        && FileBytes.fill(
                            UnsafeMutableRawBufferPointer(rebasing: other[0..<size]), from: copy, at: start) == size
                        && memcmp(one.baseAddress, other.baseAddress, size) == 0
                }
            }
            guard isSame else { throw .unreadable }
        }
    }

    private static func isSame(_ one: stat, _ other: stat) -> Bool {
        one.st_size == other.st_size && one.st_mtimespec.tv_sec == other.st_mtimespec.tv_sec
            && one.st_mtimespec.tv_nsec == other.st_mtimespec.tv_nsec
            && one.st_ctimespec.tv_sec == other.st_ctimespec.tv_sec
            && one.st_ctimespec.tv_nsec == other.st_ctimespec.tv_nsec
    }
}
