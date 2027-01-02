import Foundation

/// What is known of a file without opening it.
public struct ProbeFacts: Sendable, Equatable {
    public let isRegularFile: Bool
    public let isOnHomeVolume: Bool
    public let isLocalVolume: Bool
    /// Its contents are in the cloud, and reading would download them.
    public let isDataless: Bool
    public let isUbiquitous: Bool
    public let size: Int64

    public init(
        isRegularFile: Bool, isOnHomeVolume: Bool, isLocalVolume: Bool, isDataless: Bool, isUbiquitous: Bool,
        size: Int64
    ) {
        self.isRegularFile = isRegularFile
        self.isOnHomeVolume = isOnHomeVolume
        self.isLocalVolume = isLocalVolume
        self.isDataless = isDataless
        self.isUbiquitous = isUbiquitous
        self.size = size
    }
}

/// Which files may be read while they are still being dragged. The user has not given them to Zivlet yet,
/// so a read must never ask for permission or download anything. The path alone is judged first, before the file is
/// touched, and only places known to be harmless pass: the home folder's own ordinary folders, and /Users/Shared.
public struct PreDropProbePolicy: Sendable {
    /// Folders of the home folder that macOS guards, or that hold other apps' and cloud services' files.
    private static let guardedFolders: Set<String> = [
        "desktop", "documents", "downloads", "library", "pictures", "movies", "music",
    ]
    /// Libraries that macOS guards wherever they are.
    private static let guardedPackages = [
        ".photoslibrary", ".photolibrary", ".migratedphotolibrary", ".aplibrary", ".musiclibrary", ".tvlibrary",
    ]
    private static let users = "users"
    private static let shared = "shared"

    /// The home folder's name in /Users; nil when it is anywhere else, and then nothing in it is read.
    private let homeName: String?

    public init(home: URL) {
        let parts = Self.parts(of: home.path)
        homeName = parts.count == 2 && parts[0] == Self.users ? parts[1] : nil
    }

    /// Judges the path's text only; touches no file.
    public func allowsPath(_ url: URL) -> Bool {
        guard url.isFileURL, (url.host() ?? "").isEmpty else { return false }
        let path = url.path(percentEncoded: false)
        let parts = Self.parts(of: path)
        // A hidden part also covers "..", /.vol and /.file, which lead elsewhere.
        guard path.hasPrefix("/"), !path.contains("\0"), parts.count > 2, parts[0] == Self.users,
            !parts.contains(where: { $0.hasPrefix(".") || Self.isGuardedPackage($0) })
        else { return false }
        return parts[1] == Self.shared || (parts[1] == homeName && !Self.guardedFolders.contains(parts[2]))
    }

    public static func allows(_ facts: ProbeFacts) -> Bool {
        facts.isRegularFile && facts.isOnHomeVolume && facts.isLocalVolume && !facts.isDataless && !facts.isUbiquitous
    }

    private static func isGuardedPackage(_ part: String) -> Bool { guardedPackages.contains { part.hasSuffix($0) } }

    /// The path's parts as a disk that ignores case compares them. Upper case first: "ſ" and the Kelvin sign become
    /// plain letters only that way.
    static func parts(of path: String) -> [String] {
        path.split(separator: "/").map { part in
            let visible = part.unicodeScalars.filter { !$0.properties.isDefaultIgnorableCodePoint }
            return String(String.UnicodeScalarView(visible)).uppercased().lowercased()
        }
    }
}
