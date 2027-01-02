import EngineOfficeCrypto
import Foundation
import ZivletCore

// Makes, locks, unlocks and checks Word, Excel and PowerPoint files, to compare Zivlet with other programs. A dev
// tool: not shipped, not gated. `ProbeCommand.usage` lists what it does. Every password is asked for, or read as a
// line of standard input. It ends with 0 when all is well, 1 when the file or a password is not, 2 when it was called
// wrongly.

func say(_ line: String, to handle: FileHandle = .standardOutput) {
    try? handle.write(contentsOf: Data((line + "\n").utf8))
}

do {
    let command = try ProbeCommand(Array(CommandLine.arguments.dropFirst()))
    exit(try await command.run() ? 0 : 1)
} catch let failure as ProbeFailure {
    say(failure.message, to: .standardError)
    exit(failure.status)
} catch {
    say("zivlet-office-probe: \(error.localizedDescription)", to: .standardError)
    exit(1)
}
