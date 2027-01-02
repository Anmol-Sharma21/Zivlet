import Darwin
import Foundation
import ZivletCore
import ZivletEngineKit
import os

/// An output in the app's own folder, checked there and ready to be renamed into place. No worker was ever given that
/// folder or had these files.
public struct HeldOutput: Sendable, Equatable {
    enum Contents: Sendable, Equatable {
        case file
        /// A flat folder of files, by name.
        case files([String])
        /// A folder with folders, without the held folder's own path.
        case tree(StagedTree.Contents)
    }

    let url: URL
    let format: FormatID
    let contents: Contents
    /// The one item of an extraction keeps its name; nil: the output gets its job's.
    var ownName: OutputName?
    /// What the job left out, for the card.
    var skipped: SkippedItems?

    var isFolder: Bool { contents != .file }

    /// The files in a folder; nil for a file.
    var fileCount: Int? {
        switch contents {
        case .file: nil
        case .files(let names): names.count
        case .tree(let contents): contents.items.count { !$0.isFolder }
        }
    }

    func with(skipped: SkippedItems?) -> HeldOutput {
        HeldOutput(url: url, format: format, contents: contents, ownName: ownName, skipped: skipped)
    }
}

extension Publisher {
    /// Takes the job's output out of the folder its writer had (`OutputIntake`), and checks what it took: what the job
    /// asked for, whatever a worker says. `writerIsGone`: nothing can write in the staging any more, so a volume without
    /// clones needs no copy. Honours the calling task's cancel. What is left after an error goes with the staging
    /// (`discard`).
    public func hold(_ output: StagedOutput, for request: JobRequest, writerIsGone: Bool = false) throws(JobError)
        -> HeldOutput
    {
        guard StagingDirectory.folder(of: output.url)?.lastPathComponent == "\(Self.stagingPrefix)\(request.id)" else {
            throw .invalidDestination
        }
        let format = registry.format(request.target)
        let way: OutputIntake.Way = writerIsGone ? .moved : .copied
        // The request says what kind of output this is, never the worker.
        guard output.isTree == request.isExtraction else { throw OutputIntake.replaced }
        if output.isTree {
            return try holdTree(output, format: format.id, way: way, quarantine: request.quarantine)
                .with(skipped: output.skipped)
        }
        guard let itemCount = output.itemCount else {
            guard output.url.lastPathComponent == "\(StagingDirectory.stagedName).\(format.canonicalExtension)" else {
                throw .invalidDestination
            }
            return try hold(output.url, format: format.id, rules: .file, way: way, quarantine: request.quarantine)
                .with(skipped: output.skipped)
        }
        guard output.url.lastPathComponent == StagingDirectory.stagedName else { throw .invalidDestination }
        let held = try hold(output.url, format: format.id, rules: .pages, way: way, quarantine: request.quarantine)
        guard case .files(let items) = held.contents, itemCount > 0, items.count == itemCount,
            items.allSatisfy({
                !$0.hasPrefix(".") && StagedFolder.isSafeName($0) && registry.formatID(fileName: $0) == format.id
            })
        else {
            release(held.url.deletingLastPathComponent())
            throw .verificationFailed("The output folder does not hold the files it should.")
        }
        return held.with(skipped: output.skipped)
    }

    /// Any output by its own rules.
    func hold(
        _ staged: URL, format: FormatID, rules: OutputIntake.Rules, way: OutputIntake.Way, quarantine: Data?
    ) throws(JobError) -> HeldOutput {
        let intake = OutputIntake(
            rules: rules, way: way, attributes: OutputAttributes(quarantine: quarantine, calls: calls))
        let source = try StagingDirectory.openFolder(holding: staged)
        defer { close(source) }
        let folder = try StagingDirectory.claimHeld(for: staged)
        do throws(JobError) {
            return try take(staged, from: source, into: folder, format: format, intake: intake)
        } catch {
            release(folder)
            throw error
        }
    }

    private func take(_ staged: URL, from source: Int32, into folder: URL, format: FormatID, intake: OutputIntake)
        throws(JobError) -> HeldOutput
    {
        let target = try StagingDirectory.openPrivate(folder)
        defer { close(target) }
        let items = try intake.take(staged.lastPathComponent, from: source, into: target)
        let isFolder = items.first?.isFolder == true
        guard isFolder == (intake.rules.maxDepth > 0) else { throw OutputIntake.replaced }
        return HeldOutput(
            url: folder.appending(
                path: staged.lastPathComponent, directoryHint: isFolder ? .isDirectory : .notDirectory),
            format: format, contents: isFolder ? .files(items.dropFirst().map(\.path).sorted()) : .file)
    }

    /// The job fails for another reason already, and the staging's own clean-up tries this again.
    func release(_ folder: URL) {
        do {
            try StagingDirectory.removeFolder(folder)
        } catch {
            Self.logger.error("Held output not removed: \(error.logDescription, privacy: .public)")
        }
    }
}
