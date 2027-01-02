import EngineOfficeCrypto
import Foundation
import ZivletCore
import ZivletEngineKit

/// Runs the engine as the app's worker does, its check of the result included, in a folder of its own.
enum ProbeJob {
    static func run(_ mode: ProtectSpec.Mode, _ file: URL, to output: URL, _ secrets: JobSecrets) async throws {
        try await staged(mode, file, beside: output, secrets) { try FileManager.default.moveItem(at: $0, to: output) }
    }

    /// Unlocks the file to a private place for as long as `body` looks at it.
    static func opened<Value>(_ file: URL, _ secrets: JobSecrets, _ body: (URL) throws -> Value) async throws -> Value {
        try await staged(.unlock, file, beside: FileManager.default.temporaryDirectory, secrets, body)
    }

    private static func staged<Value>(
        _ mode: ProtectSpec.Mode, _ file: URL, beside place: URL, _ secrets: JobSecrets, _ body: (URL) throws -> Value
    ) async throws -> Value {
        guard let format = FormatRegistry.standard.formatID(fileName: file.lastPathComponent),
            ProtectFamily(format: format) == .office
        else { throw ProbeFailure(message: "zivlet-office-probe: not a Word, Excel or PowerPoint file", status: 1) }
        let manager = FileManager.default
        let folder = try manager.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: place, create: true)
        defer { try? manager.removeItem(at: folder) }
        let job = JobID()
        let workspace = folder.appending(path: ".zivlet-\(job)", directoryHint: .isDirectory)
        try manager.createDirectory(
            at: workspace, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let staged = workspace.appending(path: "staged").appendingPathExtension(file.pathExtension)
        try Data().write(to: staged)
        do throws(JobError) {
            try await execute(mode, file, format, job, staged, secrets)
        } catch {
            throw ProbeFailure.job(error)
        }
        return try body(staged)
    }

    private static func execute(
        _ mode: ProtectSpec.Mode, _ file: URL, _ format: FormatID, _ job: JobID, _ staged: URL, _ secrets: JobSecrets
    ) async throws(JobError) {
        let engine = OfficeEngine()
        let request = try JobRequest(
            id: job, input: InputItem(url: file, format: format, byteCount: 1),
            operation: .protect(ProtectSpec(mode: mode)), destination: staged.deletingLastPathComponent())
        let plan = try await engine.prepare(request, workspace: JobWorkspace(job: job, stagedFile: staged))
        let output = try await engine.execute(plan, context: ExecutionContext(), secrets: secrets)
        try await engine.verify(output, plan: plan, secrets: secrets)
    }
}
