import Foundation
import ZivletCore

@testable import ZivletEngineKit

extension URL {
    static let sampleRoot = URL(fileURLWithPath: "/work/.zivlet-job/staged", isDirectory: true)
}

extension ArchiveEntry {
    static func file(_ path: String, size: Int64 = 1, mode: UInt16 = 0o644) -> ArchiveEntry {
        ArchiveEntry(path: Array(path.utf8), kind: .file, mode: mode, size: size)
    }
    static func folder(_ path: String, mode: UInt16 = 0o755) -> ArchiveEntry {
        ArchiveEntry(path: Array(path.utf8), kind: .folder, mode: mode)
    }
    static func symlink(_ path: String, to target: String) -> ArchiveEntry {
        ArchiveEntry(path: Array(path.utf8), kind: .symlink, linkTarget: Array(target.utf8))
    }
    static func hardlink(_ path: String, to target: String) -> ArchiveEntry {
        ArchiveEntry(path: Array(path.utf8), kind: .hardlink, linkTarget: Array(target.utf8))
    }
}

extension EntryDecision {
    /// Where the entry goes, as a path inside the folder; nil when it is left out.
    var path: String? {
        switch self {
        case .write(let destination), .copy(_, let destination): destination.relativePath
        case .link, .skip: nil
        }
    }

    var permissions: UInt16? {
        switch self {
        case .write(let destination), .copy(_, let destination): destination.permissions
        case .link, .skip: nil
        }
    }

    var skipReason: ArchiveSkipReason? {
        if case .skip(let reason) = self { return reason }
        return nil
    }
}

/// What the policy says about the entries of one archive, in order.
func decisions(for entries: [ArchiveEntry], root: URL = .sampleRoot) throws -> [EntryDecision] {
    var policy = ArchiveEntryPolicy(root: root)
    return try entries.map { try policy.decide($0) }
}

func paths(_ entries: ArchiveEntry...) throws -> [String?] { try decisions(for: entries).map(\.path) }

/// An empty folder of its own, removed afterwards.
func withScratchFolder<T>(_ body: (URL) throws -> T) throws -> T {
    let folder = FileManager.default.temporaryDirectory.appending(path: "zivlet-archive-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    return try body(folder)
}
