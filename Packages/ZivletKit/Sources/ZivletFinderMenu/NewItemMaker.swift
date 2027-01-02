import Foundation

public enum NewItemError: String, Error, Equatable, Sendable {
    case invalidName, missingTemplate, notWritable, noFreeName, failed
}

/// Makes new files and folders with Foundation calls only: a path never reaches a shell or a script, so a folder's
/// name cannot run anything. Nothing is ever replaced; a taken name gets the next number.
public struct NewItemMaker: Sendable {
    static let fileStem = "Untitled"
    static let folderName = "untitled folder"
    static let maxNameBytes = 255
    static let maxCandidates = 9_999

    private let templates: URL

    /// `templates` holds the blank documents (`NewFileKind.templateName`).
    public init(templates: URL) { self.templates = templates }

    public func makeFolder(in folder: URL) throws(NewItemError) -> URL {
        try firstFree(stem: Self.folderName, ext: "", in: folder, hint: .isDirectory) { url in
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        }
    }

    public func makeFile(_ kind: NewFileKind, in folder: URL) throws(NewItemError) -> URL {
        try write(contents(of: kind), stem: Self.fileStem, ext: kind.fileExtension, in: folder)
    }

    /// A name the person typed, with any extension or none. A known extension starts as that kind, so it opens.
    public func makeFile(named typed: String, in folder: URL) throws(NewItemError) -> URL {
        let name = typed.trimmingCharacters(in: .whitespaces)
        guard Self.isUsable(name) else { throw .invalidName }
        let ext = (name as NSString).pathExtension
        let stem = ext.isEmpty ? name : (name as NSString).deletingPathExtension
        let data = try NewFileKind(fileExtension: ext).map { kind throws(NewItemError) in try contents(of: kind) }
        return try write(data ?? Data(), stem: stem, ext: ext, in: folder)
    }

    private static func isUsable(_ name: String) -> Bool {
        guard !name.isEmpty, name != ".", name != "..", name.utf8.count <= maxNameBytes else { return false }
        return !name.unicodeScalars.contains {
            $0 == "/" || $0 == ":" || $0.properties.generalCategory == .control
        }
    }

    private func contents(of kind: NewFileKind) throws(NewItemError) -> Data {
        guard let template = kind.templateName else { return Data(kind.contents.utf8) }
        do {
            return try Data(contentsOf: templates.appending(path: template, directoryHint: .notDirectory))
        } catch {
            throw .missingTemplate
        }
    }

    private func write(_ data: Data, stem: String, ext: String, in folder: URL) throws(NewItemError) -> URL {
        try firstFree(stem: stem, ext: ext, in: folder, hint: .notDirectory) { url in
            try data.write(to: url, options: .withoutOverwriting)
        }
    }

    /// Creating is the check: each candidate is made exclusively, so nothing can take the name in between.
    private func firstFree(
        stem: String, ext: String, in folder: URL, hint: URL.DirectoryHint, create: (URL) throws -> Void
    ) throws(NewItemError) -> URL {
        for number in 1...Self.maxCandidates {
            let name = stem + (number == 1 ? "" : " \(number)") + (ext.isEmpty ? "" : ".\(ext)")
            let url = folder.appending(path: name, directoryHint: hint)
            do {
                try create(url)
                return url
            } catch CocoaError.fileWriteFileExists {
                continue
            } catch CocoaError.fileWriteNoPermission, CocoaError.fileWriteVolumeReadOnly {
                throw .notWritable
            } catch {
                throw .failed
            }
        }
        throw .noFreeName
    }
}
