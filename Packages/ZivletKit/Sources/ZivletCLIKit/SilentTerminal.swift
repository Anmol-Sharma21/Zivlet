import Darwin
import Dispatch
import Synchronization

/// The terminals whose typing is hidden for a password. Whatever stops or ends the process must show typing again
/// first, as the setting is the terminal's and outlives the process, and going on must hide it again: a shell may have
/// put its own setting back meanwhile.
enum SilentTerminal {
    private struct Prompt {
        let text: String
        let before: termios
        let silent: termios
    }

    private struct State {
        var prompts: [Int32: Prompt] = [:]
        var signals: [any DispatchSourceSignal] = []
    }

    private static let state = Mutex(State())

    /// Hides typing on `terminal` and shows `text`; false when it is no terminal.
    static func begin(_ text: String, on terminal: Int32) -> Bool {
        state.withLock { state in
            var before = termios()
            guard tcgetattr(terminal, &before) == 0 else { return false }
            var silent = before
            silent.c_lflag &= ~tcflag_t(ECHO | ECHONL)
            guard set(silent, on: terminal) else { return false }
            if state.prompts.isEmpty { state.signals = watch() }
            state.prompts[terminal] = Prompt(text: text, before: before, silent: silent)
            show(text, on: terminal)
            return true
        }
    }

    static func end(on terminal: Int32) {
        state.withLock { state in
            guard let prompt = state.prompts.removeValue(forKey: terminal) else { return }
            _ = set(prompt.before, on: terminal)
            show("\n", on: terminal)
            guard state.prompts.isEmpty, !state.signals.isEmpty else { return }
            state.signals.forEach { $0.cancel() }
            state.signals = []
            signal(SIGTSTP, SIG_DFL)
        }
    }

    /// Before the process stops or ends.
    static func showTyping() {
        state.withLock { state in
            for (terminal, prompt) in state.prompts { _ = set(prompt.before, on: terminal) }
        }
    }

    /// When the process goes on. What was typed in between showed, and is thrown away.
    static func hideTyping() {
        state.withLock { state in
            for (terminal, prompt) in state.prompts where set(prompt.silent, on: terminal) {
                show(prompt.text, on: terminal)
            }
        }
    }

    /// Ctrl-Z stops the process only once typing shows again. Empty when Ctrl-Z was ignored from the start.
    private static func watch() -> [any DispatchSourceSignal] {
        guard !isIgnored(SIGTSTP) else { return [] }
        signal(SIGTSTP, SIG_IGN)
        let stop = source(SIGTSTP) {
            showTyping()
            kill(getpid(), SIGSTOP)
        }
        return [stop, source(SIGCONT, hideTyping)]
    }

    private static func source(_ number: Int32, _ action: @escaping @Sendable () -> Void) -> any DispatchSourceSignal {
        let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
        source.setEventHandler(handler: action)
        source.resume()
        return source
    }

    static func isIgnored(_ number: Int32) -> Bool {
        var current = sigaction()
        sigaction(number, nil, &current)
        return unsafeBitCast(current.__sigaction_u.__sa_handler, to: Int.self) == unsafeBitCast(SIG_IGN, to: Int.self)
    }

    /// At once, without `TCSAFLUSH`, which waits until the terminal has shown everything and so for ever on one that is
    /// paused. What was typed before is thrown away either way: it was not meant for this prompt. A process that is put
    /// in the background stops inside the call, and tries again when it goes on.
    private static func set(_ settings: termios, on terminal: Int32) -> Bool {
        tcflush(terminal, TCIFLUSH)
        var settings = settings
        while tcsetattr(terminal, TCSANOW, &settings) != 0 { if errno != EINTR { return false } }
        return true
    }

    private static func show(_ text: String, on terminal: Int32) {
        let bytes = Array(text.utf8)
        _ = write(terminal, bytes, bytes.count)
    }
}
