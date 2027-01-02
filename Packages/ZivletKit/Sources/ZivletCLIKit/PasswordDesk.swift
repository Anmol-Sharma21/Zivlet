import Foundation
import ZivletCore

/// Why a command ends before its jobs have.
enum Stop: Error, Sendable, Equatable {
    case cancelled
    case usage(UsageError)
}

/// Hands out passwords for one command: the piped one for every file that needs one, or one asked for each file. It
/// keeps the piped one only, and wipes it at the end; what it hands out is a copy that its job wipes.
actor PasswordDesk {
    private let stdin: (any PasswordSource)?
    private let terminal: (any PasswordSource)?
    private var piped: JobSecret?

    /// `stdin` is nil unless `--password-stdin` was given; then nobody is asked.
    init(stdin: (any PasswordSource)?, terminal: (any PasswordSource)?) {
        (self.stdin, self.terminal) = (stdin, stdin == nil ? terminal : nil)
    }

    nonisolated var canAsk: Bool { stdin != nil || terminal != nil }

    /// The password that opens a locked file; nil when none was given, and then the file's own error stands.
    func existing(for name: String) async throws(Stop) -> JobSecret? {
        do {
            if let stdin { return try await pipedCopy(stdin) }
            return try await terminal?.read("Password for \(TerminalText.name(name)): ")
        } catch {
            if error == .cancelled { throw .cancelled }
            return nil
        }
    }

    /// A new password: piped, or typed twice.
    func new() async throws(Stop) -> JobSecret {
        do {
            if let stdin { return try await pipedCopy(stdin) }
            guard let terminal else { throw Stop.usage(Self.nowhereToAsk) }
            let first = try await terminal.read("New password: ")
            let again = try await terminal.read("The same again: ")
            defer { again.wipe() }
            guard Self.same(first, again) else {
                first.wipe()
                throw Stop.usage(UsageError("The two passwords are not the same."))
            }
            return first
        } catch let stop as Stop {
            throw stop
        } catch let problem as PasswordProblem where problem != .cancelled {
            throw .usage(UsageError(problem.message))
        } catch {
            throw .cancelled
        }
    }

    func wipe() {
        piped?.wipe()
        piped = nil
    }

    private static let nowhereToAsk = UsageError(
        "There is no terminal to ask for the password on. Use --password-stdin.")

    private func pipedCopy(_ source: any PasswordSource) async throws(PasswordProblem) -> JobSecret {
        if let piped { return piped.copy() }
        let read = try await source.read("")
        piped = read
        return read.copy()
    }

    private static func same(_ first: JobSecret, _ second: JobSecret) -> Bool {
        first.withBytes { one in second.withBytes { two in one.elementsEqual(two) } }
    }
}
