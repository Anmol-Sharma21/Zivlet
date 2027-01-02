import Darwin
import Foundation

/// Access to one file or folder, which travels as bytes to the process that is to have it.
///
/// A plain bookmark finds its volume by UUID. That of an exFAT stick is made from a serial number, which two sticks
/// written from one image share, as do two formatted at the same moment. macOS then looks on the one that came first:
/// every file on the other is not found, or is another file of the same path. So the bookmark is made and resolved
/// relative to its volume's root, which is found by its path.
public struct FileGrant: Codable, Sendable, Equatable {
    private static let options: URL.BookmarkResolutionOptions = [
        .withoutUI, .withoutMounting, .withoutImplicitStartAccessing,
    ]

    public let bookmark: Data
    /// Where the volume is mounted.
    public let volume: String

    /// With the rights of the process that makes it.
    public init(for file: URL) throws {
        var info = statfs()
        guard statfs(file.path, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        volume = withUnsafeBytes(of: info.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        bookmark = try file.bookmarkData(
            options: [], includingResourceValuesForKeys: nil, relativeTo: Self.root(volume))
    }

    /// For a grant that is none, in tests.
    init(bookmark: Data, volume: String) {
        self.bookmark = bookmark
        self.volume = volume
    }

    /// Where the file is; access to it is not started yet.
    public func resolved() throws -> URL {
        var isStale = false
        return try URL(
            resolvingBookmarkData: bookmark, options: Self.options, relativeTo: Self.root(volume),
            bookmarkDataIsStale: &isStale)
    }

    private static func root(_ volume: String) -> URL { URL(filePath: volume, directoryHint: .isDirectory) }
}
