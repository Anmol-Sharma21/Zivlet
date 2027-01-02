import ArchiveTestSupport
import Darwin
import EngineArchive
import Foundation
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

/// Runs the engine's three steps as the worker does, in a job's own staging folder.
struct ArchiveRig {
    /// What a wrong password is answered with. ZipCrypto lets 1 in 256 through its check, and then only the file's
    /// checksum is wrong.
    static func refusals(isWeak: Bool) -> [JobError?] {
        [.wrongPassword] + (isWeak ? [.unsupportedInput(.damagedOrOtherPassword)] : [])
    }

    let dir: TempDir
    let engine: ArchiveEngine

    init(engine: ArchiveEngine = ArchiveEngine()) throws {
        dir = try TempDir()
        self.engine = engine
    }

    struct Done {
        let plan: ExecutionPlan
        let output: StagedOutput
    }

    func url(_ name: String) -> URL { dir.url.appending(path: name) }

    func file(_ name: String, _ data: Data) throws -> URL {
        try data.write(to: url(name))
        return url(name)
    }

    func archive(_ name: String, _ format: ArchiveWriter.Format, _ entries: [TestEntry]) throws -> URL {
        try ArchiveWriter.write(format, entries, to: url(name))
    }

    func convert(
        _ source: URL, _ from: FormatID, to target: FormatID, secrets: JobSecrets? = nil,
        context: ExecutionContext = ExecutionContext()
    ) async throws -> Done {
        try await run(source, from, .convert(target), secrets: secrets, context: context)
    }

    func run(
        _ source: URL, _ format: FormatID, _ operation: JobOperation, secrets: JobSecrets? = nil,
        context: ExecutionContext = ExecutionContext()
    ) async throws -> Done {
        let size = try FileManager.default.attributesOfItem(atPath: source.path)[.size] as? Int64
        let request = try JobRequest(
            input: InputItem(url: source, format: format, byteCount: size ?? 0), operation: operation,
            destination: dir.url)
        let folder = url(JobWorkspace.stagingFolderPrefix + "\(request.id)")
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let staged = folder.appending(path: "staged.\(request.target.rawValue)")
        #expect(FileManager.default.createFile(atPath: staged.path, contents: nil))
        let workspace = JobWorkspace(job: request.id, stagedFile: staged)
        let plan = try await engine.prepare(request, workspace: workspace, secrets: secrets)
        let output = try await engine.execute(plan, context: context, secrets: secrets)
        try await engine.verify(output, plan: plan, secrets: secrets)
        return Done(plan: plan, output: output)
    }
}
