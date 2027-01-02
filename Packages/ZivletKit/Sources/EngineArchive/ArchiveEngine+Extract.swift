import Darwin
import Foundation
import ZivletCore
import ZivletEngineKit

/// EXTRACT: an archive's files and folders, in the job's staged folder.
extension ArchiveEngine {
    /// The longest counter a taken name gets, for the limit on paths.
    private static let longestCounter = " 9999"

    static func extractStage(_ request: JobRequest, _ spec: ExtractSpec) -> ArchiveStage {
        let name = OutputNamer().extracted(source: request.input.fileName).stem + longestCounter
        return ArchiveStage(
            source: request.input.url, sourceFormat: request.input.format,
            work: .extract(published: request.destination.appending(path: name, directoryHint: .isDirectory)),
            volumes: spec.volumes.map(\.url))
    }

    func extract(
        _ stage: ArchiveStage, published: URL, plan: ExecutionPlan, context: ExecutionContext, secrets: JobSecrets?
    ) async throws(JobError) -> StagedOutput {
        let password = secrets?.input
        return try await Self.blocking(watchdog) { flag throws(JobError) in
            let source = try ArchiveSource(stage.source, stage.sourceFormat, volumes: stage.volumes, flag: flag)
            let folder = try StagedFolder.make(replacing: plan.stagedFile)
            return try Self.eachForm(of: password) { password throws(JobError) in
                // What an attempt with another form of the password left.
                try Self.empty(folder)
                // The app's limit counts the copy it takes where the volume has no clones.
                let free = min(try Self.freeBytes(in: folder), context.outputByteLimit ?? .max)
                let target = ArchiveExtractor.Target(folder: folder, published: published, freeBytes: free)
                let result = try ArchiveExtractor(
                    source, password: password, into: target, flag: flag, progress: context.progress
                ).run()
                return try Self.output(result, in: folder, format: plan.outputFormat, flag)
            }
        }
    }

    private static func output(
        _ result: ArchiveExtractor.Result, in folder: URL, format: FormatID, _ flag: CancellationFlag
    )
        throws(JobError) -> StagedOutput
    {
        let layout = try ExtractLayout.decide(written: result.written, skipped: result.skipped)
        let item: String? = if case .item(let name) = layout { name } else { nil }
        // Counted on the disk: paths may have made folders that no entry names.
        let contents = try StagedTree.check(folder, publishing: item) { flag.isCancelled }
        return StagedOutput(
            format: format, url: folder, byteCount: contents.byteCount, itemCount: contents.items.count, isTree: true,
            publishedItem: item, skipped: result.skipped.adding(result.findings))
    }

    func verifyExtraction(_ output: StagedOutput) async throws(JobError) {
        try await Self.blocking(watchdog) { flag throws(JobError) in
            let contents = try StagedTree.check(output.url, publishing: output.publishedItem) { flag.isCancelled }
            guard contents.items.count == output.itemCount, contents.byteCount == output.byteCount else {
                throw .verificationFailed(Self.verifyMessage)
            }
        }
    }

    private static func empty(_ folder: URL) throws(JobError) {
        let directory = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw .publishFailed(errno: errno) }
        defer { close(directory) }
        for name in try StagedFolder.entries(of: directory) { try StagedFolder.remove(named: name, in: directory) }
    }

    /// From the file system itself: the value for "important usage" can be zero or missing on FAT.
    private static func freeBytes(in folder: URL) throws(JobError) -> Int64 {
        var info = statfs()
        guard statfs(folder.path, &info) == 0 else { throw .invalidDestination }
        let (bytes, overflow) = UInt64(info.f_bavail).multipliedReportingOverflow(by: UInt64(info.f_bsize))
        return overflow ? .max : Int64(clamping: bytes)
    }
}
