import Darwin
import Foundation

/// The link in `~/.local/bin` that makes `zivlet` work in a terminal: no admin rights, and nothing that is not
/// Zivlet's own is ever replaced or removed.
public nonisolated struct CommandLineLink: Sendable {
    enum State: Equatable {
        case notInstalled, installed
        /// A link to another or an earlier copy of Zivlet, there or gone.
        case otherCopy
        /// A file, a folder or somebody else's link.
        case taken
    }

    enum Failure: Error, Equatable {
        case taken, moveFirst, failed

        var message: String {
            switch self {
            case .taken: "Something else is named zivlet in ~/.local/bin. Zivlet leaves it alone."
            case .moveFirst: "Move Zivlet to your Applications folder first, then install the tool."
            case .failed: "Zivlet couldn't change ~/.local/bin. Check that you can write to that folder."
            }
        }
    }

    static let pathLine = #"export PATH="$HOME/.local/bin:$PATH""#

    private static let ownSuffix = ".app/Contents/MacOS/zivlet-cli"
    private let tool: URL
    private let home: URL

    /// `tool` is the executable inside the app.
    init(tool: URL, home: URL) { (self.tool, self.home) = (tool, home) }

    /// The link for this app; nil when the app carries no tool.
    public static func standard(bundle: URL = Bundle.main.bundleURL) -> CommandLineLink? {
        let tool = bundle.appending(path: "Contents/MacOS/zivlet-cli", directoryHint: .notDirectory)
        guard FileManager.default.isExecutableFile(atPath: tool.path) else { return nil }
        return CommandLineLink(tool: tool, home: FileManager.default.homeDirectoryForCurrentUser)
    }

    var state: State {
        var info = stat()
        guard lstat(link.path, &info) == 0 else { return .notInstalled }
        guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: link.path) else { return .taken }
        if target == tool.path { return .installed }
        return target.hasSuffix(Self.ownSuffix) ? .otherCopy : .taken
    }

    /// Whether a new terminal window finds the tool, as far as the shell's own files say. They are only read: running
    /// a shell to ask it would run whatever they hold, in Zivlet's name.
    var looksOnPath: Bool {
        let files = [
            ".zshenv", ".zprofile", ".zshrc", ".zlogin", ".profile", ".bash_profile", ".bashrc",
            ".config/fish/config.fish", ".config/fish/fish_variables",
        ]
        return files.contains { name in
            guard let text = try? String(contentsOf: home.appending(path: name), encoding: .utf8) else { return false }
            return text.split(whereSeparator: \.isNewline).contains { line in
                line.contains(".local/bin") && line.first { !$0.isWhitespace } != "#"
            }
        }
    }

    func install() throws(Failure) {
        guard !AppLocation.needsMove(bundlePath: tool.path) else { throw .moveFirst }
        guard state != .installed else { return }
        guard state != .otherCopy else { return try moveHere() }
        do {
            try FileManager.default.createDirectory(
                at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Fails when something took the name meanwhile; it never replaces anything.
            try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: tool.path)
        } catch {
            throw state == .taken ? .taken : .failed
        }
    }

    /// Exchanges the link to another copy of Zivlet for one to this copy, in one step, so `zivlet` always works. What
    /// comes out is looked at again: if something else took the name meanwhile, it is put back.
    private func moveHere() throws(Failure) {
        let folder = link.deletingLastPathComponent()
        let new = folder.appending(path: ".zivlet-" + UUID().uuidString, directoryHint: .notDirectory)
        guard symlink(tool.path, new.path) == 0 else { throw .failed }
        guard renamex_np(new.path, link.path, UInt32(RENAME_SWAP)) == 0 else {
            unlink(new.path)
            throw .failed
        }
        guard Self.isOwn(new.path) else {
            if renamex_np(new.path, link.path, UInt32(RENAME_SWAP)) == 0 { unlink(new.path) }
            throw .taken
        }
        unlink(new.path)
    }

    private static func isOwn(_ path: String) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: path))?.hasSuffix(ownSuffix) ?? false
    }

    func uninstall() throws(Failure) { try removeOwn() }

    private var link: URL { home.appending(path: ".local/bin/zivlet", directoryHint: .notDirectory) }

    private func removeOwn() throws(Failure) {
        switch state {
        case .notInstalled: return
        case .taken: throw .taken
        case .installed, .otherCopy: if unlink(link.path) != 0 { throw .failed }
        }
    }
}
