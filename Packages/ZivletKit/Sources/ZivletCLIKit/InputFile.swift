import Darwin
import Foundation
import ZivletCore

/// One file as it was typed, and what the jobs read for it.
struct InputFile: Sendable, Equatable {
    let typed: String
    let url: URL
    /// The folder results go beside; not the read file's own when that is a copy.
    let folder: URL
    let isCopy: Bool
}

/// A file that could not even be handed to a job, in one sentence.
struct InputProblem: Error, Sendable, Equatable {
    let message: String

    static let missing = InputProblem(message: "There is no such file.")
    static let link = InputProblem(message: "This is a link. Name the file it points to.")
    static let folder = InputProblem(message: "This is a folder, not a file.")
    static let notAllowed = InputProblem(message: "macOS didn't allow reading this file.")
    static let noCopy = InputProblem(message: "This file's name has characters Zivlet can't use. Rename it first.")
}

/// Typed names → absolute files with no `..` and no linked folder in the path, which is what the runtime and the
/// worker accept. The runtime checks each file again when it opens it.
enum InputResolver {
    static func resolve(
        _ typed: String, in directory: URL, scratch: ScratchFolder, takesFolders: Bool = false
    ) -> Result<InputFile, InputProblem> {
        Result { () throws(InputProblem) -> InputFile in
            let full = (typed.hasPrefix("/") ? typed : directory.path + "/" + typed) as NSString
            let isFolder = try checkKind(full as String) == S_IFDIR
            guard takesFolders || !isFolder else { throw .folder }
            guard let parent = realpath(full.deletingLastPathComponent, nil) else { throw .missing }
            defer { free(parent) }
            let folder = URL(filePath: String(cString: parent), directoryHint: .isDirectory)
            let url = folder.appending(
                path: full.lastPathComponent, directoryHint: isFolder ? .isDirectory : .notDirectory)
            guard hasControls(url.lastPathComponent) else {
                return InputFile(typed: typed, url: url, folder: folder, isCopy: false)
            }
            guard !isFolder else { throw .noCopy }
            return InputFile(typed: typed, url: try copy(url, scratch), folder: folder, isCopy: true)
        }
    }

    /// What is there, if it can be read; never a link.
    private static func checkKind(_ path: String) throws(InputProblem) -> mode_t {
        var info = stat()
        guard lstat(path, &info) == 0 else {
            throw errno == EACCES || errno == EPERM ? .notAllowed : .missing
        }
        let kind = info.st_mode & S_IFMT
        guard kind != S_IFLNK else { throw .link }
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw errno == EACCES || errno == EPERM ? .notAllowed : .missing }
        close(descriptor)
        return kind
    }

    /// The runtime refuses paths with control characters, for good reasons (they reach helpers and logs). Such a
    /// file is read from a copy with a clean name, which costs nothing on the same disk, and its result goes beside
    /// the original under the clean name.
    private static func copy(_ original: URL, _ scratch: ScratchFolder) throws(InputProblem) -> URL {
        let folder: URL
        do {
            folder = try scratch.url().appending(path: UUID().uuidString, directoryHint: .isDirectory)
        } catch {
            throw .noCopy
        }
        let copy = folder.appending(path: cleaned(original.lastPathComponent), directoryHint: .notDirectory)
        guard mkdir(folder.path, 0o700) == 0 else { throw .noCopy }
        let flags = copyfile_flags_t(COPYFILE_DATA | COPYFILE_NOFOLLOW | COPYFILE_EXCL)
        guard
            clonefile(original.path, copy.path, UInt32(CLONE_NOFOLLOW)) == 0
                || copyfile(original.path, copy.path, nil, flags) == 0
        else { throw .noCopy }
        // A clone is locked when its original is, and could not be removed.
        guard lchflags(copy.path, 0) == 0 else { throw .noCopy }
        return copy
    }

    private static func hasControls(_ name: String) -> Bool { name.unicodeScalars.contains(where: isControl) }

    private static func cleaned(_ name: String) -> String {
        name.unicodeScalars.reduce(into: "") { $0.unicodeScalars.append(isControl($1) ? "-" : $1) }
    }

    private static func isControl(_ scalar: Unicode.Scalar) -> Bool { scalar.properties.generalCategory == .control }
}
