import Foundation
import ZivletCore
import ZivletEngineKit

/// Hardlinks on their way into a ZIP, which has none: each becomes a file with the contents of the one it names. Those
/// have gone by when the link turns up, so they are read again in passes of their own, after the last entry.
struct HardlinkCopies {
    struct Copy {
        let destination: ArchiveDestination
        let permissions: UInt16
        let modified: timespec
    }

    /// A file up to this size is held in memory and written to all its links at once.
    static let maxHeldBytes: Int64 = 64_000_000
    /// Larger ones give one link a pass. Links still waiting after these are left out.
    static let maxPasses = 8

    /// The entry that holds the contents behind each path written so far, by its place in the archive.
    private var origins: [String: Int] = [:]
    private var waiting: [Int: [Copy]] = [:]

    var isEmpty: Bool { waiting.isEmpty }
    var count: Int { waiting.values.reduce(0) { $0 + $1.count } }

    mutating func wrote(_ destination: ArchiveDestination, entry index: Int) {
        origins[destination.relativePath] = index
    }

    /// False when the file it names is not one that was written.
    mutating func add(_ copy: Copy, of source: ArchiveDestination) -> Bool {
        guard let index = origins[source.relativePath] else { return false }
        origins[copy.destination.relativePath] = index
        waiting[index, default: []].append(copy)
        return true
    }

    /// The copies to make while entry `index` goes by: all of them when it is small enough to hold, else one.
    mutating func take(_ index: Int, size: Int64) -> [Copy] {
        guard let copies = waiting[index] else { return [] }
        let taken = size <= Self.maxHeldBytes ? copies : Array(copies.prefix(1))
        let rest = Array(copies.dropFirst(taken.count))
        waiting[index] = rest.isEmpty ? nil : rest
        return taken
    }
}
