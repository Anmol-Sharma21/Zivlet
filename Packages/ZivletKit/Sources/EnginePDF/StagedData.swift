import Darwin
import Foundation
import ZivletCore

/// Writes bytes this engine made into a file that was just created.
enum StagedData {
    static func write(_ data: Data, to file: FileHandle) throws(JobError) {
        do {
            try file.write(contentsOf: data)
            try file.close()
        } catch {
            throw isFull(error) ? .diskFull : .writeFailed(PDFEngine.writeMessage)
        }
    }

    /// A file that was not there before.
    static func create(_ url: URL) throws(JobError) -> FileHandle {
        let file = open(url.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard file >= 0 else { throw errno == ENOSPC ? .diskFull : .writeFailed(PDFEngine.writeMessage) }
        return FileHandle(fileDescriptor: file, closeOnDealloc: true)
    }

    private static func isFull(_ error: any Error) -> Bool {
        let codes = [Int(ENOSPC), Int(EDQUOT)]
        let error = error as NSError
        let cause = error.userInfo[NSUnderlyingErrorKey] as? NSError
        return error.code == NSFileWriteOutOfSpaceError
            || [error, cause].contains { $0?.domain == NSPOSIXErrorDomain && codes.contains($0?.code ?? 0) }
    }
}
