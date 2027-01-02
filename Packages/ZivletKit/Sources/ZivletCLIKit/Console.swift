import Darwin
import Synchronization

/// stdout and stderr, written with `write(2)`: nothing is buffered when the tool ends, and a reader that goes away
/// (`zivlet formats | head -1`) ends the printing, not the work.
public final class Console: Sendable {
    /// What became of stdout.
    enum Loss: Sendable, Equatable {
        case none
        /// The reader closed its end: it has what it wanted.
        case readerGone
        /// A full disk, for example: what was printed is not all there.
        case failed
    }

    let outIsTerminal: Bool
    let errIsTerminal: Bool
    private let out: Int32
    private let err: Int32
    private let outLoss = Mutex(Loss.none)
    private let errLoss = Mutex(Loss.none)

    public init(out: Int32 = STDOUT_FILENO, err: Int32 = STDERR_FILENO) {
        (self.out, self.err) = (out, err)
        (outIsTerminal, errIsTerminal) = (isatty(out) == 1, isatty(err) == 1)
    }

    var loss: Loss { outLoss.withLock { $0 } }

    func print(_ text: String) { Self.write(text, to: out, outLoss) }

    /// One line for the person, never part of the result.
    func note(_ line: String) { Self.write(line + "\n", to: err, errLoss) }

    /// Text on stderr as it is, for the progress line.
    func draw(_ text: String) { Self.write(text, to: err, errLoss) }

    private static func write(_ text: String, to descriptor: Int32, _ loss: borrowing Mutex<Loss>) {
        loss.withLock { loss in
            guard loss == .none else { return }
            loss = send(Array(text.utf8), to: descriptor)
        }
    }

    private static func send(_ bytes: [UInt8], to descriptor: Int32) -> Loss {
        var sent = 0
        while sent < bytes.count {
            let count = bytes[sent...].withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
            if count > 0 {
                sent += count
                continue
            }
            switch errno {
            case EINTR: continue
            case EAGAIN: waitUntilWritable(descriptor)
            case EPIPE: return .readerGone
            default: return .failed
            }
        }
        return .none
    }

    private static func waitUntilWritable(_ descriptor: Int32) {
        var wait = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
        _ = poll(&wait, 1, -1)
    }
}
