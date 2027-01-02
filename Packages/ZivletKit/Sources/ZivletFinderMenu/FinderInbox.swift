import Foundation
import ZivletCore
import ZivletWheelCore

public enum FinderInboxError: Error, Equatable, Sendable { case tooManyItems }

/// The folder the extension and the app share: the app publishes what it can run (`state.json`), the extension
/// leaves one file per chosen command in `requests/`, and the app takes them. Files, not a URL scheme, so a web page
/// cannot send Zivlet a command; the folder is the person's alone.
public struct FinderInbox: Sendable {
    /// Posted without contents after a request is written, so a running app takes it at once.
    public static let notification = Notification.Name("app.zivlet.Zivlet.finderRequest")
    /// A request older than this is not run: the person has moved on.
    static let maxAge: TimeInterval = 60
    static let maxBytes = 4 << 20
    private static let ownerOnly = 0o700

    private struct Request: Codable {
        let created: Date
        let selection: WheelSelection
    }

    private let folder: URL
    private var requests: URL { folder.appending(path: "requests", directoryHint: .isDirectory) }
    private var stateFile: URL { folder.appending(path: "state.json", directoryHint: .notDirectory) }

    public init(folder: URL) { self.folder = folder }

    /// `~/Library/Application Support/Zivlet/FinderMenu`, from the real home folder: the extension's own is its
    /// sandbox container.
    public static func standard() -> FinderInbox {
        let home = getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) } ?? NSHomeDirectory()
        return FinderInbox(
            folder: URL(filePath: home, directoryHint: .isDirectory)
                .appending(path: "Library/Application Support/Zivlet/FinderMenu", directoryHint: .isDirectory))
    }

    public func publish(_ state: FinderMenuState) throws {
        try makePrivate(folder)
        try JSONEncoder().encode(state).write(to: stateFile, options: .atomic)
    }

    /// Nil until the app has published one this build can read.
    public func state() -> FinderMenuState? {
        guard let data = try? Data(contentsOf: stateFile) else { return nil }
        return try? JSONDecoder().decode(FinderMenuState.self, from: data)
    }

    public func send(_ selection: WheelSelection, at now: Date = Date()) throws {
        let data = try JSONEncoder().encode(Request(created: now, selection: selection))
        guard data.count <= Self.maxBytes else { throw FinderInboxError.tooManyItems }
        try makePrivate(requests)
        try data.write(to: requests.appending(path: "\(UUID().uuidString).json"), options: .atomic)
    }

    /// Every waiting request, oldest first; each file is removed before its request is returned, so none runs twice.
    public func take(at now: Date = Date()) -> [WheelSelection] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: requests, includingPropertiesForKeys: keys)) ?? []
        let waiting = files.filter { $0.pathExtension == "json" }.compactMap { file -> Request? in
            let request = Self.read(file)
            guard (try? FileManager.default.removeItem(at: file)) != nil else { return nil }
            return request
        }
        return waiting.filter { request in
            let age = now.timeIntervalSince(request.created)
            return age >= 0 && age <= Self.maxAge && Self.isValid(request.selection)
        }
        .sorted { $0.created < $1.created }.map(\.selection)
    }

    private static func read(_ file: URL) -> Request? {
        guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
            values.isRegularFile == true, values.fileSize ?? .max <= maxBytes,
            let data = try? Data(contentsOf: file)
        else { return nil }
        return try? JSONDecoder().decode(Request.self, from: data)
    }

    private static func isValid(_ selection: WheelSelection) -> Bool {
        guard !selection.urls.isEmpty, selection.urls.allSatisfy(\.isFileURL) else { return false }
        switch (selection.mode, selection.target) {
        case (.convert, .convert), (.tools, .tool), (.actions, .action): return true
        default: return false
        }
    }

    private func makePrivate(_ url: URL) throws {
        try FileManager.default.createDirectory(
            at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: Self.ownerOnly])
        try FileManager.default.setAttributes([.posixPermissions: Self.ownerOnly], ofItemAtPath: url.path)
    }
}
