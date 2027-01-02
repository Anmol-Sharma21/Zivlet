import Darwin
import Foundation
import ZivletCore

/// Where a password comes from. Nothing here ever prints, logs or keeps one.
protocol PasswordSource: Sendable {
    /// The password typed or piped after `prompt`; the caller wipes it.
    func read(_ prompt: String) async throws(PasswordProblem) -> JobSecret
}

enum PasswordProblem: Error, Sendable, Equatable {
    case cancelled, empty, tooLong, unreadable

    var message: String {
        switch self {
        case .cancelled: "Cancelled."
        case .empty: "The password is empty."
        case .tooLong: "Use a password of 127 bytes or fewer."
        case .unreadable: "The password could not be read."
        }
    }
}

/// Reads one line of secret bytes: never through `String` or stdio, whose buffers cannot be wiped, and never longer
/// than a password may be. It looks up every 100 ms to see whether the command was cancelled.
enum SecretLine {
    static let longest = 127
    private static let pollMilliseconds: Int32 = 100

    static func read(from descriptor: Int32, cancellation: Cancellation) throws(PasswordProblem) -> JobSecret {
        // One byte more than the longest shows that it is too long, and one for a carriage return.
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: longest + 2, alignment: 1)
        defer {
            if let base = buffer.baseAddress { _ = memset_s(base, buffer.count, 0, buffer.count) }
            buffer.deallocate()
        }
        var count = 0
        while count < buffer.count, try next(from: descriptor, into: buffer, at: count, cancellation) { count += 1 }
        if count > 0, buffer[count - 1] == UInt8(ascii: "\r") { count -= 1 }
        guard count > 0 else { throw .empty }
        guard count <= longest else { throw .tooLong }
        return JobSecret(bytes: buffer[..<count])
    }

    /// Reads one byte; false at the end of the line or of the input.
    private static func next(
        from descriptor: Int32, into buffer: UnsafeMutableRawBufferPointer, at index: Int, _ cancellation: Cancellation
    ) throws(PasswordProblem) -> Bool {
        while true {
            if cancellation.isCancelled { throw .cancelled }
            var wait = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            let ready = poll(&wait, 1, pollMilliseconds)
            if ready == 0 || (ready < 0 && errno == EINTR) { continue }
            guard ready > 0 else { throw .unreadable }
            switch Darwin.read(descriptor, buffer.baseAddress?.advanced(by: index), 1) {
            case 1: return buffer[index] != UInt8(ascii: "\n")
            case 0: return false
            default: if errno != EINTR && errno != EAGAIN { throw .unreadable }
            }
        }
    }
}

/// The one password of `--password-stdin`: the first line.
struct PipedPassword: PasswordSource {
    let descriptor: Int32
    var cancellation = Cancellation()

    func read(_ prompt: String) async throws(PasswordProblem) -> JobSecret {
        try SecretLine.read(from: descriptor, cancellation: cancellation)
    }
}

/// The prompt on the terminal itself, so that it works while stdin and stdout are pipes. Nothing typed shows, and the
/// terminal is put back however the prompt ends. `readpassphrase` is not used: it swaps the process's signal handlers
/// while it waits, and the tool's own Ctrl-C would be lost.
struct TerminalPassword: PasswordSource {
    let path: String
    let cancellation: Cancellation

    init(path: String = "/dev/tty", cancellation: Cancellation) {
        (self.path, self.cancellation) = (path, cancellation)
    }

    /// Whether there is a terminal to ask on at all.
    static func isThere(path: String = "/dev/tty") -> Bool {
        let descriptor = open(path, O_RDWR | O_NOCTTY | O_CLOEXEC)
        guard descriptor >= 0 else { return false }
        close(descriptor)
        return true
    }

    func read(_ prompt: String) async throws(PasswordProblem) -> JobSecret {
        let terminal = open(path, O_RDWR | O_NOCTTY | O_CLOEXEC)
        guard terminal >= 0 else { throw .unreadable }
        defer { close(terminal) }
        guard SilentTerminal.begin(prompt, on: terminal) else { throw .unreadable }
        defer { SilentTerminal.end(on: terminal) }
        return try SecretLine.read(from: terminal, cancellation: cancellation)
    }
}
