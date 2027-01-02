import EngineOfficeCrypto
import Foundation

// Replays files through the Office reader's fuzz target, for crash files that libFuzzer saved. A dev tool:
// not shipped, not gated. Usage:
//   zivlet-cfb-fuzz <file or folder>...     one line per file, then a count per outcome
//   zivlet-cfb-fuzz --seeds <folder>        writes the four containers a fuzzing run starts from

func say(_ line: String, to handle: FileHandle = .standardOutput) {
    try? handle.write(contentsOf: Data((line + "\n").utf8))
}

func fail(_ line: String) -> Never {
    say(line, to: .standardError)
    exit(2)
}

/// A file itself, or the files directly in a folder, by name.
func files(_ path: String) throws -> [URL] {
    let url = URL(filePath: path)
    guard try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { return [url] }
    return try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isRegularFileKey])
        .filter { try $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
}

func replay(_ paths: [String]) throws {
    let outcomes = try paths.flatMap(files).map { file in
        // Named first, so the line is there when the file crashes the reader.
        say("\(file.lastPathComponent):")
        let outcome = FuzzTarget.Outcome(rawValue: FuzzTarget.run([UInt8](try Data(contentsOf: file))))
        say("  \(outcome.map { "\($0)" } ?? "unknown")")
        return outcome
    }
    for outcome in FuzzTarget.Outcome.allCases {
        let count = outcomes.count { $0 == outcome }
        if count > 0 { say("\(outcome): \(count)") }
    }
}

func writeSeeds(_ path: String) throws {
    let folder = URL(filePath: path, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for seed in try FuzzTarget.seeds() {
        try Data(seed.bytes).write(to: folder.appending(path: seed.name + ".cfb"))
    }
}

let arguments = Array(CommandLine.arguments.dropFirst())
do {
    switch (arguments.first, arguments.count) {
    case (nil, _): fail("usage: zivlet-cfb-fuzz <file or folder>... | --seeds <folder>")
    case ("--seeds", 2): try writeSeeds(arguments[1])
    case ("--seeds", _): fail("usage: zivlet-cfb-fuzz --seeds <folder>")
    default: try replay(arguments)
    }
} catch {
    fail("zivlet-cfb-fuzz: \(error.localizedDescription)")
}
