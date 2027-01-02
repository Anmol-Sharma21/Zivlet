import Darwin
import EngineMedia
import Foundation
import ZivletCore
import ZivletRuntime
import ZivletSettings

/// The `zivlet` process: everything here touches the real process, and everything else is `CommandRunner`.
public enum CommandLineTool {
    /// How long Ctrl-C waits for the jobs to clean up after themselves before the tool does it for them.
    private static let stopLimit = DispatchTimeInterval.seconds(8)
    private static let cleanUpLimit = DispatchTimeInterval.seconds(2)
    private static let signals = [SIGINT, SIGTERM, SIGHUP, SIGQUIT]

    public static func main() -> Never {
        runFromRealPath()
        signal(SIGPIPE, SIG_IGN)
        let cancellation = Cancellation()
        let sources = signals.compactMap { watch($0, cancellation) }
        let runner = CommandRunner(
            console: Console(), cancellation: cancellation, makeServices: services,
            stdin: standardInput(cancellation),
            terminal: TerminalPassword.isThere() ? TerminalPassword(cancellation: cancellation) : nil,
            directory: URL(filePath: FileManager.default.currentDirectoryPath, directoryHint: .isDirectory),
            version: version())
        let arguments = Array(CommandLine.arguments.dropFirst())
        Task {
            let code = await runner.run(arguments)
            // A job that could not be interrupted may have staged files still; its folder is ours to remove.
            OrphanReaper().reapOwn(within: cleanUpLimit)
            exit(code.rawValue)
        }
        withExtendedLifetime(sources) { dispatchMain() }
    }

    /// Started through a link (`~/.local/bin/zivlet`), the process takes the link's folder for its bundle and finds
    /// neither the worker nor the helpers. So it starts itself again from the real file, inside the app. The second
    /// start has the real path already, so this happens once.
    private static func runFromRealPath() {
        var size = UInt32(0)
        _NSGetExecutablePath(nil, &size)
        var path = [CChar](repeating: 0, count: Int(size))
        guard _NSGetExecutablePath(&path, &size) == 0, let real = realpath(path, nil) else { return }
        defer { free(real) }
        guard strcmp(path, real) != 0 else { return }
        execv(real, CommandLine.unsafeArgv)
    }

    /// The first signal cancels; a second one, or jobs that do not stop, ends the process after removing what its own
    /// jobs had staged. Nil for a signal that was ignored at the start, which stays so: that is how `nohup` works.
    private static func watch(_ number: Int32, _ cancellation: Cancellation) -> (any DispatchSourceSignal)? {
        guard !SilentTerminal.isIgnored(number) else { return nil }
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
        source.setEventHandler {
            guard !cancellation.isCancelled else { return stopNow() }
            cancellation.cancel()
            DispatchQueue.global().asyncAfter(deadline: .now() + stopLimit, execute: stopNow)
        }
        source.resume()
        return source
    }

    @Sendable private static func stopNow() {
        SilentTerminal.showTyping()
        OrphanReaper().reapOwn(within: cleanUpLimit)
        ScratchFolder.removeOwn()
        _exit(ExitCode.cancelled.rawValue)
    }

    /// A terminal on stdin would show the password, so it is asked there without echo.
    private static func standardInput(_ cancellation: Cancellation) -> any PasswordSource {
        isatty(STDIN_FILENO) == 1
            ? TerminalPassword(cancellation: cancellation)
            : PipedPassword(descriptor: STDIN_FILENO, cancellation: cancellation)
    }

    private static func version() -> String {
        let info = Bundle.main.infoDictionary ?? [:]
        let (version, build) = (info["CFBundleShortVersionString"], info["CFBundleVersion"])
        return "\(version as? String ?? "unknown") (\(build as? String ?? "unknown"))"
    }

    /// The app's own wiring, with no image engine in this process to fall back to: a file is opened in the worker or
    /// not at all. What an earlier run left behind is removed first, by the same rule as at the app's launch.
    @Sendable private static func services() async -> CommandServices {
        OrphanReaper().reapInBackground { _ in }
        ScratchFolder.sweep()
        let settings = await SettingsStore.stored()
        let worker = WorkerSelection.standard()
        let text = TextService(selection: worker)
        let choice = settings.text.language
        let conversions = ConversionService.standard(
            worker: worker, recognitionLanguages: { await ReadCommand.languages(text, choice) })
        await conversions.use(
            fallbackFolder: URL(filePath: settings.output.fallbackFolder, directoryHint: .isDirectory))
        let media = MediaEngine()
        return CommandServices(
            conversions: conversions, text: text, codes: CodeService(selection: worker),
            inspectMedia: { url, format in
                do throws(JobError) {
                    return .success(try await media.inspect(url, format: format))
                } catch {
                    return .failure(error)
                }
            }, textLanguages: { choice })
    }
}
