import Foundation

/// A file's bytes, read a piece at a time at any place: from memory (a mapping of Zivlet's own file) or from an open
/// file. The user's own files are only ever opened: a mapping of a file that another program shortens ends
/// the process with SIGBUS, where a read only comes back short.
struct FileBytes: Sendable {
    private enum Storage {
        case memory(Data)
        case file(FileHandle)
    }

    private let storage: Storage
    /// The size when the file was opened.
    let count: Int

    init(_ bytes: Data) {
        // A slice keeps its parent's indices; places here count from zero.
        storage = .memory(bytes.startIndex == 0 ? bytes : Data(bytes))
        count = bytes.count
    }

    /// Opens a regular file of at most `limit` bytes, not through a symlink and without waiting for a pipe.
    init(reading url: URL, limit: Int) throws(CFBError) {
        let (handle, info) = try Self.open(url)
        guard info.st_size <= limit else { throw .tooLarge }
        storage = .file(handle)
        count = Int(info.st_size)
    }

    /// A regular file, open for reading, and what it is now.
    static func open(_ url: URL) throws(CFBError) -> (handle: FileHandle, info: stat) {
        let descriptor = Foundation.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw .unreadable }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw .unreadable }
        return (handle, info)
    }

    /// Fills `buffer` from `offset` on; false when the file does not hold that much any more, or cannot be read.
    func read(at offset: Int, into buffer: UnsafeMutableRawBufferPointer) -> Bool {
        guard offset >= 0, buffer.count <= count - offset else { return false }
        switch storage {
        case .memory(let bytes):
            bytes.copyBytes(to: buffer, from: offset..<(offset + buffer.count))
            return true
        case .file(let handle):
            return Self.fill(buffer, from: handle, at: offset) == buffer.count
        }
    }

    /// `count` bytes from `offset` on.
    func bytes(at offset: Int, count: Int) throws(CFBError) -> [UInt8] {
        var isWhole = false
        let bytes = [UInt8](unsafeUninitializedCapacity: count) { buffer, filled in
            isWhole = read(at: offset, into: UnsafeMutableRawBufferPointer(buffer))
            filled = isWhole ? count : 0
        }
        guard isWhole else { throw .truncated }
        return bytes
    }

    /// Reads until `buffer` is full or the file ends, and returns how much that was; nil when it cannot be read.
    static func fill(_ buffer: UnsafeMutableRawBufferPointer, from handle: FileHandle, at offset: Int) -> Int? {
        var done = 0
        while done < buffer.count {
            let rest = UnsafeMutableRawBufferPointer(rebasing: buffer[done...])
            let got = pread(handle.fileDescriptor, rest.baseAddress, rest.count, off_t(offset + done))
            if got < 0, errno == EINTR { continue }
            guard got >= 0 else { return nil }
            if got == 0 { break }
            done += got
        }
        return done
    }
}
