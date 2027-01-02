import Foundation
import Synchronization
import ZivletCore
import ZivletRuntime

/// Tells how far the jobs are, on stderr: one JSON object a line for a program, one redrawn line for a person at a
/// terminal, nothing otherwise.
final class ProgressReporter: Sendable {
    enum Style: Sendable, Equatable { case silent, line, objects }

    private let console: Console
    private let style: Style
    /// The last whole percent told for each file, so a line is written only when it says something new.
    private let told = Mutex<[String: Int]>([:])

    init(console: Console, options: OutputOptions) {
        self.console = console
        style = options.streamsProgress ? .objects : console.errIsTerminal && !options.json ? .line : .silent
    }

    /// `names` are the files as they were typed.
    func show(_ snapshot: BatchSnapshot, names: [URL: String]) {
        switch style {
        case .silent: return
        case .line: if isNews("", snapshot.fraction) { draw(snapshot.fraction) }
        case .objects:
            for item in snapshot.items {
                guard let name = item.source.flatMap({ names[$0.url] }), let fraction = Self.fraction(item.state),
                    isNews(name, fraction)
                else { continue }
                console.note(Self.line(name, fraction))
            }
        }
    }

    /// Takes the redrawn line away before anything else is printed.
    func clear() {
        if style == .line { console.draw("\r\u{1B}[K") }
    }

    private func draw(_ fraction: Double) { console.draw("\r\u{1B}[K\(Self.percent(fraction))%") }

    static func line(_ name: String, _ fraction: Double) -> String {
        JSONValue.object([
            "event": .string("progress"), "input": .string(name), "fraction": .number(Double(percent(fraction)) / 100),
        ]).text
    }

    /// A failed file has no progress to tell; the result says what happened.
    private static func fraction(_ state: JobState) -> Double? {
        switch state {
        case .running(let progress): progress.fraction
        case .verifying, .publishing, .succeeded: 1
        default: nil
        }
    }

    private static func percent(_ fraction: Double) -> Int { Int((min(1, max(0, fraction)) * 100).rounded(.down)) }

    private func isNews(_ name: String, _ fraction: Double) -> Bool {
        let percent = Self.percent(fraction)
        return told.withLock { told in
            guard told[name].map({ percent > $0 }) ?? true else { return false }
            told[name] = percent
            return true
        }
    }
}
