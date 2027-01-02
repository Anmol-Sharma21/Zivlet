/// How the tool ends: scripts rely on these numbers, so they never change.
public enum ExitCode: Int32, Sendable, Equatable {
    case success = 0
    /// At least one file failed; the others are saved.
    case someFailed = 1
    /// The command line itself is wrong; nothing ran.
    case usage = 2
    /// A format or a pair of formats Zivlet can't convert.
    case unsupported = 3
    /// Ctrl-C, or the terminal went away.
    case cancelled = 130
}

/// A command line that cannot run, in one sentence for stderr.
struct UsageError: Error, Sendable, Equatable {
    let message: String
    let exit: ExitCode
    /// The command whose help would explain it.
    let verb: Verb?

    init(_ message: String, verb: Verb? = nil, exit: ExitCode = .usage) {
        self.message = message
        self.verb = verb
        self.exit = exit
    }
}
