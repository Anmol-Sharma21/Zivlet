import Darwin
import EngineArchive
import EngineImage
import EngineMedia
import EngineOfficeCrypto
import EnginePDF
import EngineVision
import Foundation
import Synchronization
import TestSupport
import WorkerTestSupport
import ZivletCore
import ZivletEngineKit
import ZivletIPC
import ZivletWorkerCore

@testable import ZivletCLIKit
@testable import ZivletRuntime

/// What one run of the tool did.
struct ToolResult {
    let exit: ExitCode
    let out: String
    let err: String
}

/// Answers each prompt with the next of its words, and remembers the prompts.
final class ScriptedPassword: PasswordSource {
    private let answers: Mutex<[String]>
    let prompts = Mutex<[String]>([])

    init(_ answers: [String]) { self.answers = Mutex(answers) }

    func read(_ prompt: String) async throws(PasswordProblem) -> JobSecret {
        prompts.withLock { $0.append(prompt) }
        let next = answers.withLock { $0.isEmpty ? nil : $0.removeFirst() }
        guard let next else { throw .cancelled }
        return JobSecret(utf8: next)
    }
}

/// The tool over the app's runtime, with the worker's real engines in a loopback worker.
final class ToolRig: Sendable {
    let dir: TempDir
    let work: URL
    let cancellation = Cancellation()
    let records: JobRecordStore
    let transport: LoopbackTransport
    private let hasWorker: Bool
    private let engines: [any Engine]
    private let media: Result<MediaInfo, JobError>

    init(
        texts: [String] = ["Hello"], codes: [String] = ["https://example.com"], delay: Duration = .zero,
        hasWorker: Bool = true, media: Result<MediaInfo, JobError> = .failure(.engineMissing(.media)),
        engines: [any Engine] = []
    ) throws {
        dir = try TempDir(prefix: "zivlet-tool")
        let real = realpath(try dir.folder("work").path, nil)
        defer { free(real) }
        work = URL(filePath: real.map { String(cString: $0) } ?? "", directoryHint: .isDirectory)
        records = JobRecordStore(directory: dir.url.appending(path: "Jobs", directoryHint: .isDirectory))
        (self.hasWorker, self.media, self.engines) = (hasWorker, media, engines)
        let watchdog = PDFWatchdog(onStuck: {})
        let capabilities = VisionCapabilities(languages: [.hindi, .english], osBuild: "26A1")
        transport = LoopbackTransport(
            service: WorkerService(
                engines: [
                    PDFRewritingEngine(wrapping: ImageEngine(), watchdog: watchdog), PDFEngine(watchdog: watchdog),
                    OfficeEngine(), ArchiveEngine(),
                ],
                text: TextReader(
                    recognizer: ScriptedRecognizer(texts, delay: delay), capabilities: { capabilities }),
                codes: CodeReading(reader: CodeReader(detector: ScriptedDetector(payloads: codes))),
                pdf: PDFPreflightReader(watchdog: watchdog), office: OfficeProbeReader(), archives: ArchiveInspector(),
                creator: ZipCreator(), onIdle: {}))
    }

    func services() throws -> CommandServices {
        let bundle = hasWorker ? try dir.folder("ZivletWorker.xpc") : dir.url.appending(path: "none")
        let selection = WorkerSelection(
            workerBundle: bundle, verify: { _ throws(JobError) in }, connection: WorkerConnection(transport: transport))
        // The rig's own come first, so they get the jobs they take.
        let engines = engines + ConversionService.standardEngines(worker: selection)
        let media = media
        return CommandServices(
            conversions: ConversionService(
                scheduler: JobScheduler(engines: engines, records: records), engines: engines,
                factory: JobRequestFactory(fallbackFolder: work), worker: selection,
                locker: LockService(selection: selection, records: records)),
            text: TextService(selection: selection), codes: CodeService(selection: selection),
            inspectMedia: { _, _ in media }, textLanguages: { .english })
    }

    func run(
        _ arguments: String..., stdin: String? = nil, terminal: (any PasswordSource)? = nil
    ) async throws -> ToolResult {
        try await run(arguments, stdin: stdin, terminal: terminal)
    }

    func run(
        _ arguments: [String], stdin: String? = nil, terminal: (any PasswordSource)? = nil
    ) async throws -> ToolResult {
        let (out, err) = (try sink("out"), try sink("err"))
        let pipe = Pipe()
        try pipe.fileHandleForWriting.write(contentsOf: Data((stdin ?? "").utf8))
        try pipe.fileHandleForWriting.close()
        let services = try services()
        let runner = CommandRunner(
            console: Console(out: out.1.fileDescriptor, err: err.1.fileDescriptor), cancellation: cancellation,
            makeServices: { services },
            stdin: PipedPassword(descriptor: pipe.fileHandleForReading.fileDescriptor), terminal: terminal,
            directory: work, version: "1.2.3 (45)")
        let exit = await runner.run(arguments)
        return ToolResult(
            exit: exit, out: try String(contentsOf: out.0, encoding: .utf8),
            err: try String(contentsOf: err.0, encoding: .utf8))
    }

    private func sink(_ name: String) throws -> (URL, FileHandle) {
        let url = dir.url.appending(path: name + "-" + UUID().uuidString)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        return (url, try FileHandle(forWritingTo: url))
    }

    /// Everything in the work folder, hidden entries included, sorted.
    var listing: [String] { (try? FileManager.default.contentsOfDirectory(atPath: work.path).sorted()) ?? [] }

    func path(_ name: String) -> String { work.appending(path: name).path }

    @discardableResult
    func png(_ name: String, width: Int = 32, height: Int = 24) throws -> URL {
        let made = try TextFiles.png("made.png", in: dir, width: width, height: height)
        let place = work.appending(path: name, directoryHint: .notDirectory)
        try FileManager.default.moveItem(at: made, to: place)
        return place
    }
}
