import Foundation

/// Programs of macOS that make archives Zivlet has no writer for.
public enum SystemCommand {
    public struct Failed: Error { public let status: Int32 }

    /// Runs a program in a folder, gives it `input` and returns what it writes.
    @discardableResult
    public static func run(_ program: String, _ arguments: [String], in folder: URL, input: String = "") throws -> Data
    {
        let process = Process()
        let (stdin, stdout) = (Pipe(), Pipe())
        process.executableURL = URL(filePath: program)
        process.arguments = arguments
        process.currentDirectoryURL = folder
        (process.standardInput, process.standardOutput) = (stdin, stdout)
        process.standardError = FileHandle.nullDevice
        try process.run()
        try stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8))
        try stdin.fileHandleForWriting.close()
        let output = try stdout.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failed(status: process.terminationStatus) }
        return output
    }
}
