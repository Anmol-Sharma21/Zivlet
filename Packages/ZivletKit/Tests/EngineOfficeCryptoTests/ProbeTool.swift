import Foundation

/// Runs the built `zivlet-office-probe`, its passwords typed as lines of its input.
enum ProbeTool {
    private final class BundleToken {}

    struct Answer {
        let status: Int32
        let output: String
        let errors: String
        var all: String { output + errors }
    }

    static var url: URL {
        Bundle(for: BundleToken.self).bundleURL.deletingLastPathComponent().appending(path: "zivlet-office-probe")
    }

    static func run(_ arguments: [String], typing lines: [String]) throws -> Answer {
        let tool = Process()
        tool.executableURL = url
        tool.arguments = arguments
        let (input, output, errors) = (Pipe(), Pipe(), Pipe())
        (tool.standardInput, tool.standardOutput, tool.standardError) = (input, output, errors)
        // The pipe holds the lines until the tool reads them, if it does. Written first, it cannot be closed yet.
        try input.fileHandleForWriting.write(contentsOf: Data(lines.map { $0 + "\n" }.joined().utf8))
        try input.fileHandleForWriting.close()
        try tool.run()
        let said = output.fileHandleForReading.readDataToEndOfFile()
        let complaints = errors.fileHandleForReading.readDataToEndOfFile()
        tool.waitUntilExit()
        return Answer(
            status: tool.terminationStatus, output: String(bytes: said, encoding: .utf8) ?? "",
            errors: String(bytes: complaints, encoding: .utf8) ?? "")
    }

    /// Runs a program in a terminal of its own, which `script` makes, and types each line once its prompt is on the
    /// screen. Gives all the terminal showed, what it echoed included.
    static func inTerminal(_ command: [String], typing lines: [(prompt: String, text: String)]) throws -> Answer {
        let terminal = Process()
        terminal.executableURL = URL(filePath: "/usr/bin/script")
        terminal.arguments = ["-q", "/dev/null"] + command
        let (input, output) = (Pipe(), Pipe())
        (terminal.standardInput, terminal.standardOutput, terminal.standardError) = (input, output, output)
        try terminal.run()
        let tooLong = DispatchWorkItem { terminal.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 30, execute: tooLong)
        defer { tooLong.cancel() }

        var shown = ""
        var waiting = lines[...]
        while true {
            let piece = output.fileHandleForReading.availableData
            guard !piece.isEmpty else { break }
            shown += String(decoding: piece, as: UTF8.self)
            guard let next = waiting.first, shown.contains(next.prompt) else { continue }
            try input.fileHandleForWriting.write(contentsOf: Data((next.text + "\n").utf8))
            waiting = waiting.dropFirst()
        }
        terminal.waitUntilExit()
        return Answer(status: terminal.terminationStatus, output: shown, errors: "")
    }
}
