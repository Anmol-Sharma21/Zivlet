import Foundation
import ZivletCore

/// The sizes of Office files Zivlet takes, for the app's first look at a drop; the worker's engine holds to
/// the same ones.
public enum OfficeFileLimits {
    /// An open document: 128 MB as Finder counts it.
    public static let packageBytes: Int64 = 128_000_000
    /// A locked one, with its encryption data and tables.
    public static let containerBytes: Int64 = 130_000_000

    /// Refuses a file over the larger limit, measured where it will be read; the engine holds each kind to its own.
    public static func check(fileAt url: URL) throws(JobError) {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw .unsupportedInput(.unreadable) }
        guard Int64(info.st_size) <= containerBytes else { throw .unsupportedInput(.officeTooLarge) }
    }

    /// Refuses a file whose first bytes are neither kind's, and one over its kind's size.
    public static func check(_ header: Data, byteCount: Int64) throws(JobError) {
        let limit =
            switch OfficeSignature.classify(header) {
            case .zipPackage: packageBytes
            case .compoundFile: containerBytes
            case .other: throw JobError.unsupportedInput(.contentMismatch)
            }
        guard byteCount <= limit else { throw .unsupportedInput(.officeTooLarge) }
    }
}
