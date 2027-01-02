import Darwin
import Foundation
import ZivletCore
import ZivletEngineKit
import os

/// Staging and atomic publication. A job writes one file, or one folder of files,
/// inside its own private hidden folder, `<destination>/.zivlet-<job id>/staged.<ext>`, created
/// exclusively so two jobs never share it and on the destination's volume. The app takes the output out of there into a
/// folder of its own, gives it the input's quarantine and nothing else (`HeldOutput`), and from there
/// `ExclusiveRename` claims `<base>.<ext>`, `<base> 2.<ext>`, …: an existing file (the source included) is never
/// replaced, and case-insensitive volumes collide case-insensitively because the kernel decides.
public struct Publisher: Sendable {
    public static let stagingPrefix = JobWorkspace.stagingFolderPrefix
    static let logger = Logger(subsystem: "app.zivlet.Zivlet", category: "scheduler")
    static let quarantineName = "com.apple.quarantine"

    let namer: OutputNamer
    let registry: FormatRegistry
    let stamp: @Sendable (URL) throws(JobError) -> FileStamp
    let calls: FileCalls

    public init(namer: OutputNamer = OutputNamer(), registry: FormatRegistry = .standard) {
        self.init(namer: namer, registry: registry, stamp: FileStamp.readPublished)
    }

    init(
        namer: OutputNamer, registry: FormatRegistry, calls: FileCalls = .system,
        stamp: @escaping @Sendable (URL) throws(JobError) -> FileStamp
    ) {
        self.namer = namer
        self.registry = registry
        self.stamp = stamp
        self.calls = calls
    }

    /// `<destination>/.zivlet-<job>/staged.<ext>` inside a private folder (`StagingDirectory`).
    public func claimStaging(for request: JobRequest) throws(JobError) -> JobWorkspace {
        try claimStaging(for: request.id, in: request.destination, as: request.target)
    }

    /// The same for a job without a request: a new archive of any files.
    func claimStaging(for job: JobID, in destination: URL, as format: FormatID) throws(JobError) -> JobWorkspace {
        let ext = registry.format(format).canonicalExtension
        return JobWorkspace(job: job, stagedFile: try StagingDirectory.claim(in: destination, job: job, ext: ext))
    }

    /// Takes the output and publishes it at once; the staging is gone afterwards.
    public func publish(_ output: StagedOutput, for request: JobRequest) throws(JobError) -> PublishedOutput {
        let held = try hold(output, for: request)
        defer { discardPublished(output.url) }
        return try publish(held, for: request)
    }

    /// Publishes a held output under its own name or its job's, with the exclusive rename and the counter rule.
    public func publish(_ held: HeldOutput, for request: JobRequest) throws(JobError) -> PublishedOutput {
        if let name = held.ownName { return try publish(held, as: name, in: request.destination) }
        guard held.isFolder else {
            return try publish(held, as: namer.output(for: request), in: request.destination)
        }
        guard let name = namer.outputFolder(for: request) else {
            throw .internalInvariant("This job publishes a file, not a folder.")
        }
        return try publish(held, as: name, in: request.destination)
    }

    /// Publishes an output that is no scheduler job's under `name` in `folder`: Copy Text's `.txt` files, which
    /// the app itself wrote, and a locked archive of any files, whose worker may still have it.
    public func publish(
        _ output: StagedOutput, as name: OutputName, in folder: URL, quarantine: Data?, writerIsGone: Bool
    ) throws(JobError) -> PublishedOutput {
        let way: OutputIntake.Way = writerIsGone ? .moved : .copied
        let held =
            output.isTree
            ? try holdTree(output, format: output.format, way: way, quarantine: quarantine)
            : try hold(output.url, format: output.format, rules: .file, way: way, quarantine: quarantine)
        defer { discardPublished(output.url) }
        return try publish(held.with(skipped: output.skipped), as: name, in: folder)
    }

    private func publish(_ held: HeldOutput, as name: OutputName, in folder: URL) throws(JobError) -> PublishedOutput {
        let destination = try moveToFreeName(held.url, as: name, in: folder, isFolder: held.isFolder)
        return try published(destination, held)
    }

    /// The exclusive rename with the counter rule, out of the app's own folder.
    private func moveToFreeName(_ held: URL, as name: OutputName, in folder: URL, isFolder: Bool) throws(JobError)
        -> URL
    {
        let source = try StagingDirectory.openFolder(holding: held)
        defer { close(source) }
        let hint: URL.DirectoryHint = isFolder ? .isDirectory : .notDirectory
        for counter in [nil] + (2...OutputNamer.maxCandidates).map(Optional.some) {
            let destination = StoredName.form(
                folder.appending(path: name.rendered(counter: counter), directoryHint: hint))
            guard let code = ExclusiveRename.rename(held.lastPathComponent, in: source, to: destination) else {
                return destination
            }
            guard code == EEXIST else { throw .publishFailed(errno: code) }
        }
        throw .publishFailed(errno: EEXIST)
    }

    /// Removes a staged file and its folder after a failure or cancel. Already gone is fine; anything else is
    /// reported.
    public func discard(_ workspace: JobWorkspace) throws(JobError) {
        let away = Result { () throws(JobError) in try PrivateInput.removeAway(for: workspace.stagedFile) }
        try StagingDirectory.remove(workspace.stagedFile)
        try away.get()
    }

    /// The output is published, or is not going to be; what cannot be removed of its staging is only logged.
    private func discardPublished(_ staged: URL) {
        do {
            try StagingDirectory.remove(staged)
        } catch {
            Self.logger.error("Staging not removed: \(error.logDescription, privacy: .public)")
        }
    }

    /// The published output as it is on disk now; Undo later compares against this stamp. One that cannot be stamped is
    /// removed again: the job fails, so nothing it reports as failed may stay behind. Of a folder only what the job
    /// wrote is removed.
    private func published(_ url: URL, _ held: HeldOutput) throws(JobError) -> PublishedOutput {
        let stamp: FileStamp
        do {
            stamp = try self.stamp(url)
        } catch {
            switch held.contents {
            case .file: _ = StoredName.unlink(url.path, in: AT_FDCWD)
            case .files(let names): try StagedFolder.remove(url, only: names)
            case .tree(let contents): try StagedTree.remove(url, only: contents)
            }
            throw error
        }
        return PublishedOutput(
            url: url, format: held.format, byteCount: stamp.byteCount, fileID: stamp.fileID, modified: stamp.modified,
            itemCount: held.fileCount, contents: stamp.contents, skipped: held.skipped)
    }

    static func claimError(_ code: Int32, folder: URL) -> JobError {
        switch code {
        case EACCES, EPERM, EROFS: .permissionDenied(folder: folder.path)
        case ENOSPC, EDQUOT: .diskFull
        case ENOENT, ENOTDIR: .invalidDestination
        default: .publishFailed(errno: code)
        }
    }

    /// The `com.apple.quarantine` value of a file, or nil when it has none (propagated, never stripped).
    public static func quarantine(of url: URL) -> Data? {
        let size = getxattr(url.path, quarantineName, nil, 0, 0, 0)
        guard size > 0 else { return nil }
        var buffer = Data(count: size)
        let read = buffer.withUnsafeMutableBytes { getxattr(url.path, quarantineName, $0.baseAddress, size, 0, 0) }
        return read == size ? buffer : nil
    }
}
