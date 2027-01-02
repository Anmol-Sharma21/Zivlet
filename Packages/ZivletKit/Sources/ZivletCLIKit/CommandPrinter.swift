import EngineVision
import Foundation
import ZivletCore

/// Turns results into what is printed: one JSON document, or plain lines with the results on stdout and everything
/// else on stderr.
struct CommandPrinter: Sendable {
    let console: Console

    /// For a person on stderr, and with `--json` for a program on stdout too.
    func usage(_ error: UsageError, json: Bool) -> ExitCode {
        if json { envelope(ok: false, .object(["error": .string(error.message)])) }
        note(nil, error.message)
        if let verb = error.verb { console.note("See zivlet \(verb.rawValue) --help.") }
        return error.exit
    }

    /// The saved files' paths, one a line.
    func saved(_ items: [ItemReport], json: Bool) -> ExitCode {
        let exit = ExitCode(items.map(\.outcome))
        if json {
            envelope(ok: exit == .success, .object(["items": .array(items.map(\.json))]))
            return exit
        }
        for item in items {
            let name = item.isMerge ? item.culprit : item.inputs[0]
            switch item.outcome {
            case .saved(let output): console.print(TerminalText.name(output.url.path) + "\n")
            case .unchanged: note(name, "Already as small as it gets: left as it is.")
            case .failed(let message, _): note(name, message)
            case .cancelled: break
            }
            for line in item.notes { note(name, line) }
        }
        return exit
    }

    func text(_ items: [ReadItem<String>], json: Bool) -> ExitCode {
        if json { return reading(items) { ["text": .string($0)] } }
        let files = items.map { item in
            FileText(
                name: TerminalText.name(item.typed),
                pages: ((try? item.result.get()) ?? "").isEmpty
                    ? [] : [RecognizedPage(text: (try? item.result.get()) ?? "")])
        }
        content(TextAssembly.combine(files).text)
        for item in items where (try? item.result.get())?.isEmpty == true { note(item.typed, "No text found.") }
        return failures(items)
    }

    func codes(_ items: [ReadItem<[FoundCode]>], json: Bool) -> ExitCode {
        if json {
            return reading(items) { codes in
                [
                    "codes": .array(
                        codes.map { code in
                            let page: [String: JSONValue] = code.page.map { ["page": .integer(Int64($0))] } ?? [:]
                            return .object(
                                page.merging([
                                    "payload": .string(code.payload), "symbology": .string(code.symbology),
                                ]) { $1 })
                        })
                ]
            }
        }
        for item in items {
            guard let codes = try? item.result.get() else { continue }
            if codes.isEmpty { note(item.typed, "No codes found.") }
            if items.count > 1, !codes.isEmpty { console.print("— \(TerminalText.name(item.typed)) —\n") }
            for code in codes { content(code.payload + "\n") }
        }
        return failures(items)
    }

    func info(_ typed: String, _ result: Result<[InfoCommand.Fact], RefusedInput>, json: Bool) -> ExitCode {
        switch result {
        case .success(let facts):
            if json {
                let values = Dictionary(facts.map { ($0.key, $0.json) }, uniquingKeysWith: { first, _ in first })
                envelope(ok: true, .object(values.merging(["input": .string(typed)]) { $1 }))
            } else {
                let lines = facts.filter { !$0.label.isEmpty }.map { $0.label + ": " + TerminalText.name($0.text) }
                console.print(lines.joined(separator: "\n") + "\n")
            }
            return .success
        case .failure(let problem):
            if json {
                envelope(ok: false, .object(["input": .string(typed), "error": .string(problem.message)]))
            } else {
                note(typed, problem.message)
            }
            return problem.isUnsupported ? .unsupported : .someFailed
        }
    }

    func envelope(ok: Bool, _ data: JSONValue) { console.print(JSONValue.envelope(ok: ok, data: data)) }

    /// Both are made safe: a message may repeat what a file or an argument says.
    func note(_ name: String?, _ message: String) {
        console.note((name.map(TerminalText.name) ?? "zivlet") + ": " + TerminalText.name(message))
    }

    /// What a file says goes out as it is, but a terminal is never handed its control characters.
    private func content(_ text: String) {
        console.print(console.outIsTerminal ? TerminalText.content(text) : text)
    }

    private func reading<Value>(_ items: [ReadItem<Value>], _ value: (Value) -> [String: JSONValue]) -> ExitCode {
        let exit = Self.exit(items)
        let rows = items.map { item -> JSONValue in
            let fields: [String: JSONValue] =
                switch item.result {
                case .success(let found): value(found)
                case .failure(.failed(let message, _)): ["error": .string(message)]
                case .failure(.cancelled): ["error": .string("Cancelled.")]
                }
            return .object(fields.merging(["input": .string(item.typed)]) { $1 })
        }
        envelope(ok: exit == .success, .object(["items": .array(rows)]))
        return exit
    }

    private func failures<Value>(_ items: [ReadItem<Value>]) -> ExitCode {
        for item in items {
            if case .failure(.failed(let message, _)) = item.result { note(item.typed, message) }
        }
        return Self.exit(items)
    }

    private static func exit<Value>(_ items: [ReadItem<Value>]) -> ExitCode {
        ExitCode(
            items.map { item in
                switch item.result {
                case .success: .unchanged
                case .failure(.cancelled): .cancelled
                case .failure(.failed(let message, let isUnsupported)):
                    .failed(message, isUnsupported: isUnsupported)
                }
            })
    }
}
