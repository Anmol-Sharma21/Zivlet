import Foundation

/// A folder that not even its owner can empty or remove, by an access list that forbids it.
public struct StuckFolder: Sendable {
    public let url: URL

    /// Makes `<folder>/stuck` with a file in it.
    public init(in folder: URL) throws {
        url = folder.appending(path: "stuck", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        try Data("left".utf8).write(to: url.appending(path: "a"))
        try Self.chmod(["+a", "everyone deny delete,delete_child"], url)
    }

    /// One made before.
    public init(at url: URL) { self.url = url }

    public func release() throws { try Self.chmod(["-N"], url) }

    private static func chmod(_ arguments: [String], _ url: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/chmod")
        process.arguments = arguments + [url.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
    }
}
