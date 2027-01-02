import Darwin
import Foundation

/// Where volumes are mounted, as the kernel remembers it. Reading the table asks no volume anything, so a network share
/// whose server is gone cannot hold the caller up, as even `lstat` on it would.
struct MountTable: Sendable {
    struct Mount: Sendable, Equatable {
        let path: String
        let isLocal: Bool
    }

    /// The Data volume's own place; `/Users` and the rest of it are reached without it (firmlinks).
    private static let dataVolume = ["system", "volumes", "data"]

    let mounts: [Mount]

    static func current() -> MountTable? {
        let count = getfsstat(nil, 0, MNT_NOWAIT)
        guard count > 0 else { return nil }
        // Room for a few that are mounted in between.
        var volumes = Array(repeating: statfs(), count: Int(count) + 8)
        let size = Int32(volumes.count * MemoryLayout<statfs>.stride)
        let read = getfsstat(&volumes, size, MNT_NOWAIT)
        guard read > 0 else { return nil }
        return MountTable(
            mounts: volumes.prefix(Int(read)).map { volume in
                let path = withUnsafeBytes(of: volume.f_mntonname) { bytes in
                    String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
                }
                return Mount(path: path, isLocal: volume.f_flags & UInt32(MNT_LOCAL) != 0)
            })
    }

    /// Whether `file` is on the volume the home folder is on, and that one is in this Mac. Judges text only.
    func isOnLocalVolume(of home: URL, _ file: URL) -> Bool {
        guard let own = mount(of: home), let other = mount(of: file) else { return false }
        return own == other && mounts[own].isLocal
    }

    /// The deepest mount on the way to `url`; of two in one place, the later one covers the other.
    private func mount(of url: URL) -> Int? {
        let parts = PreDropProbePolicy.parts(of: url.path)
        return mounts.indices
            .map { (index: $0, parts: Self.place(mounts[$0].path)) }
            .filter { parts.starts(with: $0.parts) }
            .max { ($0.parts.count, $0.index) < ($1.parts.count, $1.index) }?.index
    }

    private static func place(_ path: String) -> [String] {
        let parts = PreDropProbePolicy.parts(of: path)
        return parts.starts(with: dataVolume) ? Array(parts.dropFirst(dataVolume.count)) : parts
    }
}
