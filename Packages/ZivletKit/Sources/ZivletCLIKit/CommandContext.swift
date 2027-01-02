import Darwin
import Foundation
import ZivletCore
import ZivletRuntime

/// What a running command works with.
struct CommandContext: Sendable {
    let services: CommandServices
    let console: Console
    let cancellation: Cancellation
    let desk: PasswordDesk
    let progress: ProgressReporter
    let scratch: ScratchFolder
    let directory: URL

    /// The file, if it is there and the command takes its kind. What its content is, the runtime and the worker say.
    func resolve(_ typed: String, for verb: Verb) -> Result<InputFile, RefusedInput> {
        InputResolver.resolve(typed, in: directory, scratch: scratch)
            .mapError { RefusedInput(message: $0.message, isUnsupported: false) }
            .flatMap { file in
                guard let accepted = CommandTable.formats(verb) else { return .success(file) }
                guard let format = FormatRegistry.standard.formatID(fileName: file.url.lastPathComponent) else {
                    return .failure(.unknownKind)
                }
                return accepted.contains(format) ? .success(file) : .failure(.notFor(verb))
            }
    }

    /// Any file or folder that is there, for a ZIP.
    func resolveAny(_ typed: String) -> Result<InputFile, RefusedInput> {
        InputResolver.resolve(typed, in: directory, scratch: scratch, takesFolders: true)
            .mapError { RefusedInput(message: $0.message, isUnsupported: false) }
    }

    /// Tells the service where results go: into `--out-dir`, or beside the original of a file read from a copy.
    func place(_ files: [InputFile], _ options: OutputOptions) async throws(Stop) {
        let asked = try options.outDir.map { name throws(Stop) in try folder(name) }
        let places = files.compactMap { file in
            asked.map { (file.url, $0) } ?? (file.isCopy ? (file.url, file.folder) : nil)
        }
        await services.conversions.use(outputFolders: Dictionary(places, uniquingKeysWith: { first, _ in first }))
    }

    private func folder(_ typed: String) throws(Stop) -> URL {
        let path = typed.hasPrefix("/") ? typed : directory.path + "/" + typed
        var info = stat()
        guard let real = realpath(path, nil) else {
            throw .usage(UsageError("There is no folder \(TerminalText.name(typed))."))
        }
        defer { free(real) }
        guard stat(real, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
            throw .usage(UsageError("\(TerminalText.name(typed)) is not a folder."))
        }
        return URL(filePath: String(cString: real), directoryHint: .isDirectory)
    }

    /// Runs one batch to its end while its progress is told; each file's last state and notes.
    func follow(
        _ files: [InputFile], _ run: @Sendable () async -> [URL: JobState]
    ) async -> [URL: BatchItem] {
        let names = Dictionary(files.map { ($0.url, $0.typed) }, uniquingKeysWith: { first, _ in first })
        let (snapshots, progress) = (services.conversions.snapshots, progress)
        let last = Task { () -> BatchSnapshot? in
            for await snapshot in snapshots {
                progress.show(snapshot, names: names)
                if snapshot.isFinished { return snapshot }
            }
            return nil
        }
        _ = await run()
        let items = await last.value?.items ?? []
        return Dictionary(
            items.compactMap { item in item.source.map { ($0.url, item) } }, uniquingKeysWith: { first, _ in first })
    }
}

/// A file a command does not run, and whether that is because of its kind.
struct RefusedInput: Error, Sendable, Equatable {
    let message: String
    let isUnsupported: Bool

    static let unknownKind = RefusedInput(
        message: JobErrorCopy.copy(for: .unsupportedInput(.unknownFormat)).message, isUnsupported: true)

    /// The protected formats are the longest list worth reading in a sentence.
    private static let listedFormats = 5

    static func notFor(_ verb: Verb) -> RefusedInput {
        let accepted = CommandTable.formats(verb) ?? []
        let formats = accepted.map { $0.rawValue.uppercased() }.sorted()
        let list =
            accepted == ExtractSpec.formats
            ? "archives"
            : formats.count <= listedFormats ? formats.joined(separator: ", ") + " files" : "pictures and PDFs"
        return RefusedInput(message: "zivlet \(verb.rawValue) takes \(list) only.", isUnsupported: true)
    }

    func report(_ typed: String) -> ItemReport {
        ItemReport(inputs: [typed], outcome: .failed(message, isUnsupported: isUnsupported))
    }
}

extension Sequence {
    /// The first of each that has the same key, in order.
    func uniqued<Key: Hashable>(by key: (Element) -> Key) -> [Element] {
        var seen: Set<Key> = []
        return filter { seen.insert(key($0)).inserted }
    }
}
