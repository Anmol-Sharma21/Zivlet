import Foundation
import Synchronization
import ZivletCore
import ZivletRuntime

/// Runs one command line from its words to its exit code.
struct CommandRunner: Sendable {
    let console: Console
    let cancellation: Cancellation
    let makeServices: @Sendable () async -> CommandServices
    let stdin: any PasswordSource
    /// Nil when there is no terminal to ask on.
    let terminal: (any PasswordSource)?
    let directory: URL
    let version: String

    private var printer: CommandPrinter { CommandPrinter(console: console) }

    /// A cancelled job is reported before it has removed what it staged. This is how long that may take; well below the
    /// time after which `CommandLineTool` ends the process, so that what was saved is still told.
    private static let cleanUpLimit = Duration.seconds(5)

    func run(_ arguments: [String]) async -> ExitCode {
        let exit: ExitCode
        do {
            exit = try await run(try CommandLineParser.parse(arguments))
        } catch {
            exit = printer.usage(error, json: CommandLineParser.asksForJSON(arguments))
        }
        if cancellation.isCancelled { return .cancelled }
        guard console.loss != .failed else {
            console.note("zivlet: The result could not be written out.")
            return .someFailed
        }
        return exit
    }

    private func run(_ request: CommandRequest) async throws(UsageError) -> ExitCode {
        switch request {
        case .help(let verb):
            console.print(verb.map(HelpText.command) ?? HelpText.overview())
            return .success
        case .version:
            console.print("zivlet \(version)\n")
            return .success
        case .tools(let format, let json): return tools(format, json)
        case .formats(let format, let json): return try await formats(format, json)
        default: return try await work(request)
        }
    }

    // MARK: The commands that read or save files

    private func work(_ request: CommandRequest) async throws(UsageError) -> ExitCode {
        let options = request.output
        let context = CommandContext(
            services: await makeServices(), console: console, cancellation: cancellation,
            desk: PasswordDesk(stdin: options.passwordFromStdin ? stdin : nil, terminal: terminal),
            progress: ProgressReporter(console: console, options: options), scratch: ScratchFolder(),
            directory: directory)
        let isDone = request.savesFiles ? stopOnCancel(context.services.conversions) : Finished()
        let result = await perform(request, context)
        isDone.withLock { $0 = true }
        context.progress.clear()
        context.scratch.remove()
        await context.desk.wipe()
        _ = await context.services.conversions.shutdown(within: Self.cleanUpLimit)
        // Complete only now, as a cancelled job is reported before it has cleaned up.
        for folder in await context.services.conversions.leftBehind() {
            console.note(BatchPresentation.leftBehindNote(folder))
        }
        switch result {
        case .success(let print): return print()
        case .failure(.cancelled): return .cancelled
        case .failure(.usage(let error)): throw error
        }
    }

    /// What to print, decided only when everything is over and cleaned up.
    private func perform(
        _ request: CommandRequest, _ context: CommandContext
    ) async -> Result<@Sendable () -> ExitCode, Stop> {
        let (printer, json) = (printer, request.output.json)
        do throws(Stop) {
            if let job = request.saving {
                let items = try await SaveCommand(
                    job: job.0, typed: job.1, options: request.output, context: context
                ).run()
                return .success { printer.saved(items, json: json) }
            }
            switch request {
            case .merge(let files, let options):
                let items = try await MergeCommand(typed: files, options: options, context: context).run()
                return .success { printer.saved(items, json: json) }
            case .lock(let files, let shape, let options):
                let items = try await LockCommand(
                    typed: files, shape: shape, options: options, context: context
                ).run()
                return .success { printer.saved(items, json: json) }
            case .text(let files, _, _):
                let items = try await ReadCommand(typed: files, context: context).text()
                return .success { printer.text(items, json: json) }
            case .qr(let files, _, _):
                let items = try await ReadCommand(typed: files, context: context).codes()
                return .success { printer.codes(items, json: json) }
            case .info(let file, _):
                let info = Task { await InfoCommand(typed: file, context: context).run() }
                context.cancellation.onCancel { info.cancel() }
                let facts = await info.value
                return .success { printer.info(file, facts, json: json) }
            default: return .success { .success }
            }
        } catch {
            return .failure(error)
        }
    }

    /// Ctrl-C stops every job, and any that was just about to start, until the command has ended. The commands that
    /// only read cancel their own task instead: this also closes the worker's connection, which a reading job would
    /// take for a crash and try again.
    private func stopOnCancel(_ service: ConversionService) -> Finished {
        let finished = Finished()
        cancellation.onCancel {
            Task {
                while !finished.withLock({ $0 }) {
                    _ = await service.shutdown(within: .seconds(5))
                    try? await Task.sleep(for: .milliseconds(20))
                }
            }
        }
        return finished
    }

    // MARK: The catalog

    private func formats(_ source: FormatID?, _ json: Bool) async throws(UsageError) -> ExitCode {
        let rows = CatalogCommand.formats(await makeServices().conversions.availablePairs(), from: source)
        if let source, rows.isEmpty {
            throw UsageError("Zivlet can't convert \(source.rawValue.uppercased()) files.", exit: .unsupported)
        }
        if json {
            printer.envelope(ok: true, CatalogCommand.json(rows))
        } else {
            let width = (rows.map(\.from.count).max() ?? 0) + 2
            let lines = rows.map { $0.from.padded(to: width) + $0.to.joined(separator: " ") + "\n" }
            console.print(lines.joined())
        }
        return .success
    }

    private func tools(_ format: FormatID?, _ json: Bool) -> ExitCode {
        let tools = CatalogCommand.tools(for: format)
        if json {
            printer.envelope(ok: true, CatalogCommand.json(tools))
        } else {
            for tool in tools {
                let formats =
                    CommandTable.takesAnything(tool.verb)
                    ? "any" : CatalogCommand.names(tool).joined(separator: " ")
                console.print("\(tool.verb.rawValue.padded(to: 10))\(tool.summary) (\(formats))\n")
            }
        }
        return .success
    }
}

/// Whether a command is over, shared with the task that cancels it.
final class Finished: Sendable {
    private let value = Mutex(false)
    func withLock<Result>(_ body: (inout Bool) -> Result) -> Result { value.withLock { body(&$0) } }
}

extension CommandRequest {
    var output: OutputOptions {
        switch self {
        case .convert(_, _, let options), .merge(_, let options), .split(_, _, let options),
            .compress(_, _, let options), .extract(_, let options), .lock(_, _, let options),
            .unlock(_, let options):
            options
        case .text(_, let json, let fromStdin), .qr(_, let json, let fromStdin):
            OutputOptions(json: json, passwordFromStdin: fromStdin)
        case .info(_, let json), .formats(_, let json), .tools(_, let json): OutputOptions(json: json)
        case .help, .version: OutputOptions()
        }
    }

    var savesFiles: Bool {
        switch self {
        case .merge, .lock: true
        default: saving != nil
        }
    }

    /// The commands that are one job a file.
    var saving: (SaveJob, [String])? {
        switch self {
        case .convert(let files, let target, _): (.convert(target), files)
        case .split(let files, let mode, _): (.split(mode), files)
        case .compress(let files, let level, _): (.compress(level), files)
        case .extract(let files, _): (.extract, files)
        case .unlock(let files, _): (.unlock, files)
        default: nil
        }
    }
}

extension String {
    func padded(to width: Int) -> String { self + String(repeating: " ", count: max(1, width - count)) }
}
