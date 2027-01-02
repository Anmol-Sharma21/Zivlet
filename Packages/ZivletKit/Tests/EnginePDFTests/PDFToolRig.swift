import EngineTestSupport
import Foundation
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import EnginePDF

/// A claimed staging folder and the three engine steps of one PDF tool job or conversion, as the worker runs them.
struct PDFToolRig {
    let dir: TempDir
    let workspace: JobWorkspace
    let engine: PDFEngine

    /// `target` is the format the claimed file has: a PDF for the tools, a conversion's own otherwise.
    init(engine: PDFEngine = PDFEngine(), target: FormatID = .pdf) throws {
        dir = try TempDir(prefix: "zivlet-pdf-tool")
        let job = JobID()
        let staged = try dir.folder(".zivlet-\(job)").appending(path: "staged.\(target.rawValue)")
        try Data().write(to: staged)
        workspace = JobWorkspace(job: job, stagedFile: staged)
        self.engine = engine
    }

    static func item(_ url: URL) throws -> InputItem {
        try InputItem(url: url, format: .pdf, byteCount: PDFEngine.size(of: url))
    }

    func prepare(_ spec: PDFToolSpec, _ source: URL, _ secrets: JobSecrets? = nil) async throws -> ExecutionPlan {
        try await prepare(.pdfTool(spec), source, secrets)
    }

    func prepare(
        _ operation: JobOperation, _ source: URL, _ secrets: JobSecrets? = nil, languages: [String] = []
    ) async throws -> ExecutionPlan {
        let request = try JobRequest(
            id: workspace.job, input: Self.item(source), operation: operation, destination: dir.url,
            recognitionLanguages: languages)
        return try await engine.prepare(request, workspace: workspace, secrets: secrets)
    }

    func run(
        _ spec: PDFToolSpec, _ source: URL, _ secrets: JobSecrets? = nil,
        context: ExecutionContext = ExecutionContext()
    ) async throws -> (output: StagedOutput, plan: ExecutionPlan) {
        try await run(.pdfTool(spec), source, secrets, context: context)
    }

    func run(
        _ operation: JobOperation, _ source: URL, _ secrets: JobSecrets? = nil,
        context: ExecutionContext = ExecutionContext(), languages: [String] = []
    ) async throws -> (output: StagedOutput, plan: ExecutionPlan) {
        let plan = try await prepare(operation, source, secrets, languages: languages)
        let output = try await engine.execute(plan, context: context, secrets: secrets)
        try await engine.verify(output, plan: plan, secrets: secrets)
        return (output, plan)
    }

    /// The error one of the steps ends with; nil when the job succeeds.
    func refusal(
        _ spec: PDFToolSpec, _ source: URL, _ secrets: JobSecrets? = nil,
        context: ExecutionContext = ExecutionContext()
    ) async throws -> JobError? {
        try await refusal(.pdfTool(spec), source, secrets, context: context)
    }

    func refusal(
        _ operation: JobOperation, _ source: URL, _ secrets: JobSecrets? = nil,
        context: ExecutionContext = ExecutionContext()
    ) async throws -> JobError? {
        do {
            _ = try await run(operation, source, secrets, context: context)
            return nil
        } catch let error as JobError {
            return error
        }
    }

    /// What lies in the staging folder besides an empty claimed file.
    func leftovers() throws -> [String] {
        let folder = workspace.stagedFile.deletingLastPathComponent()
        return try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted().filter {
            $0 != workspace.stagedFile.lastPathComponent || PDFEngine.size(of: workspace.stagedFile) > 0
        }
    }
}

/// Whether `data` holds `text` as UTF-8 or as UTF-16BE, which PDF strings are in.
func holds(_ data: Data, _ text: String) -> Bool {
    data.range(of: Data(text.utf8)) != nil || data.range(of: text.data(using: .utf16BigEndian) ?? Data()) != nil
}
