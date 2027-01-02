import Foundation

/// A small disk image, the same technique as the free-space tests.
public enum DiskImage {
    /// `hdiutil create -fs`'s names.
    public enum FileSystem: String, Sendable, CaseIterable {
        case fat = "MS-DOS"
        case fat32 = "MS-DOS FAT32"
        case exFAT = "ExFAT"
        case hfsPlus = "HFS+"
        case caseSensitiveAPFS = "Case-sensitive APFS"

        /// The smallest that `hdiutil` takes for each, with some room.
        public var size: String { self == .fat32 ? "64m" : "16m" }
    }

    public static func attachFAT(image: URL, mount: URL) -> Bool { attach(.fat, image: image, mount: mount) }

    public static func attach(_ fileSystem: FileSystem, image: URL, mount: URL) -> Bool {
        create(fileSystem, image: image) && attach(image, mount: mount)
    }

    public static func create(_ fileSystem: FileSystem, image: URL, size: String? = nil) -> Bool {
        run([
            "create", "-size", size ?? fileSystem.size, "-fs", fileSystem.rawValue, "-volname", "ZIVMOVE", "-quiet",
            image.path,
        ])
    }

    public static func attach(_ image: URL, mount: URL) -> Bool {
        run(["attach", image.path, "-nobrowse", "-quiet", "-mountpoint", mount.path])
    }

    /// Runs `body` with the root of a new, empty volume and detaches it on every path; nil when none can be made here.
    public static func with<T>(_ fileSystem: FileSystem, _ body: (URL) throws -> T) throws -> T? {
        let box = FileManager.default.temporaryDirectory.appending(path: "zivlet-image-\(UUID().uuidString)")
        let mount = box.appending(path: "volume", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: box) }
        defer { detach(mount) }  // Runs first. Also after a failed attach, which may have mounted it all the same.
        guard attach(fileSystem, image: box.appending(path: "image.dmg"), mount: mount) else { return nil }
        return try body(mount)
    }

    /// The same with two volumes that macOS takes for one, as two sticks written from one image are.
    public static func withTwins<T>(_ fileSystem: FileSystem, _ body: (URL, URL) throws -> T) throws -> T? {
        try with(fileSystem) { first -> T? in
            let box = FileManager.default.temporaryDirectory.appending(path: "zivlet-image-\(UUID().uuidString)")
            let mount = box.appending(path: "volume", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: box) }
            defer { detach(mount) }
            let image = box.appending(path: "image.dmg")
            try FileManager.default.copyItem(
                at: first.deletingLastPathComponent().appending(path: "image.dmg"), to: image)
            guard attach(image, mount: mount) else { return nil }
            return try body(first, mount)
        } ?? nil
    }

    public static func detach(_ mount: URL) { _ = run(["detach", mount.path, "-force", "-quiet"]) }

    private static func run(_ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}
