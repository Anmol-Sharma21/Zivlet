import Darwin
import Foundation

/// Item count and total bytes of regular files under a path (the path itself included), without following
/// symlinks. AppleDouble `._` files that some volumes add for metadata are not counted.
public struct TreeSummary: Equatable {
    let items: Int
    let bytes: Int64

    public static func read(_ url: URL) -> TreeSummary? {
        guard let root = entry(url) else { return nil }
        var summary = root
        guard (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { return root }
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys) else {
            return root
        }
        for case let child as URL in walker where !child.lastPathComponent.hasPrefix("._") {
            guard let next = entry(child) else { return nil }
            summary = TreeSummary(items: summary.items + next.items, bytes: summary.bytes + next.bytes)
        }
        return summary
    }

    private static func entry(_ url: URL) -> TreeSummary? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        let isFile = (info.st_mode & S_IFMT) == S_IFREG
        return TreeSummary(items: 1, bytes: isFile ? Int64(info.st_size) : 0)
    }
}
