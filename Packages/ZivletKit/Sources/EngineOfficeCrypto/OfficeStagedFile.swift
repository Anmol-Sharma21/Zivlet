import Foundation
import ZivletCore
import ZivletEngineKit

/// The empty staged file the app claimed, open for writing. Anything else at its place is left alone.
final class OfficeStagedFile {
    let file: FileOutput
    private let handle: FileHandle

    init(_ url: URL) throws(JobError) {
        let descriptor = Foundation.open(url.path, O_WRONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw .internalInvariant(OfficeEngine.stagedFileMessage) }
        handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        file = FileOutput(handle)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size == 0,
            info.st_uid == geteuid(), info.st_nlink == 1
        else { throw .internalInvariant(OfficeEngine.stagedFileMessage) }
    }

    /// Closes the finished file and returns its size.
    func close() throws(JobError) -> Int {
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0 else { throw .writeFailed(OfficeEngine.writeMessage) }
        do { try handle.close() } catch { throw .writeFailed(OfficeEngine.writeMessage) }
        return Int(info.st_size)
    }
}

/// Writes a package's bytes one after the other.
final class PlainFileSink: LargeStreamSink {
    private let file: FileOutput
    private var offset = 0

    init(_ file: FileOutput) { self.file = file }

    func write(_ bytes: UnsafeRawBufferPointer) throws(OfficeCryptoError) {
        do { try file.write(bytes, at: offset) } catch { throw .container(error) }
        offset += bytes.count
    }
}

/// Passes a package on and says how much of it has gone by, about once a megabyte.
final class ProgressStream: LargeStreamSink {
    private static let stepBytes = 256 * AgileSegment.byteCount

    private let sink: any LargeStreamSink
    private let total: Int
    private let progress: ProgressSink
    private var done = 0

    init(_ sink: any LargeStreamSink, total: Int, progress: ProgressSink) {
        (self.sink, self.total, self.progress) = (sink, total, progress)
    }

    func write(_ bytes: UnsafeRawBufferPointer) throws(OfficeCryptoError) {
        try sink.write(bytes)
        let before = done / Self.stepBytes
        done += bytes.count
        guard done / Self.stepBytes > before || done == total else { return }
        progress.report(Double(done) / Double(max(1, total)))
    }
}
