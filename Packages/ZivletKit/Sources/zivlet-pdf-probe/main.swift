import Darwin
import EnginePDF
import Foundation
import ZivletCore
import ZivletEngineKit

// Runs the qpdf smoke calls in a process of their own, so a test can read its standard output and error and expect
// both empty. A dev tool: not shipped, not gated. It never prints; the exit status names the step that
// failed. Usage: zivlet-pdf-probe <input.pdf> <empty folder> [memory ceiling in bytes], with three lines on standard
// input (never in the arguments): the input's password (empty for none), then the new user and owner passwords of the
// locked output. A ceiling runs the check as the worker runs one: a step past it stops this process with SIGKILL.

enum Step: Int32 {
    case usage = 64, readPasswords = 1, inspect, check, preserve, decrypt, encrypt, reopen, refuseWrong
    case merge, split, optimise, writeLike
}

func fail(_ step: Step) -> Never { exit(step.rawValue) }

func secret(_ line: String) -> JobSecret? { line.isEmpty ? nil : JobSecret(utf8: line) }

let arguments = Array(CommandLine.arguments.dropFirst())
guard (2...3).contains(arguments.count) else { fail(.usage) }
let (inputPath, folderPath) = (arguments[0], arguments[1])
let ceiling = arguments.count == 3 ? Int64(arguments[2]) : PDFLimits.maxWorkerFootprint
guard let ceiling else { fail(.usage) }
let watchdog =
    arguments.count == 3
    ? PDFWatchdog(memoryCeiling: ceiling, onStuck: { kill(getpid(), SIGKILL) })
    : PDFWatchdog.off
guard let password = readLine(), let newUser = readLine(), let newOwner = readLine() else { fail(.readPasswords) }

let input = URL(filePath: inputPath)
let folder = URL(filePath: folderPath, directoryHint: .isDirectory)
let opening = secret(password)
let user = JobSecret(utf8: newUser)
let owner = JobSecret(utf8: newOwner)

do { _ = try PDFInspector.inspect(input, password: opening) } catch { fail(.inspect) }
do {
    _ = try watchdog.guarding(inputBytes: 0) { () throws(PDFEngineError) in
        try QPDFDocumentReader.check(input, password: opening)
    }
} catch { fail(.check) }
do {
    try QPDFWriterBridge.write(
        input, password: opening, mode: .preserve, to: folder.appending(path: "preserved.pdf"))
} catch { fail(.preserve) }
do {
    try QPDFWriterBridge.write(input, password: opening, mode: .decrypt, to: folder.appending(path: "open.pdf"))
} catch { fail(.decrypt) }
let locked = folder.appending(path: "locked.pdf")
do {
    let parameters = R6Parameters(user: user, owner: owner)
    try QPDFWriterBridge.write(input, password: opening, mode: .encryptR6(parameters), to: locked)
} catch { fail(.encrypt) }
do {
    guard try PDFInspector.inspect(locked, password: user).matched == .user else { fail(.reopen) }
} catch { fail(.reopen) }
do {
    _ = try PDFInspector.inspect(locked, password: JobSecret(utf8: newUser + " but wrong"))
    fail(.refuseWrong)
} catch { guard error == .wrongPassword else { fail(.refuseWrong) } }
let source = QPDFPagesBridge.Input(url: input, password: opening)
let open = QPDFPagesBridge.Input(url: folder.appending(path: "open.pdf"), password: nil)
do {
    try QPDFPagesBridge.merge([source, open], to: folder.appending(path: "merged.pdf"))
} catch { fail(.merge) }
do {
    // Both parts are page 1, the one page every input has.
    let parts = ["part1.pdf", "part2.pdf"].map { name in
        QPDFPagesBridge.Part(pages: [1], output: folder.appending(path: name))
    }
    try QPDFPagesBridge.split(source, into: parts)
} catch { fail(.split) }
do {
    try QPDFPagesBridge.optimise(source, mode: .keepStreams, to: folder.appending(path: "kept.pdf"))
    try QPDFPagesBridge.optimise(source, mode: .recompress, to: folder.appending(path: "small.pdf"))
} catch { fail(.optimise) }
do {
    try QPDFPagesBridge.write(open, like: source, to: folder.appending(path: "like.pdf"))
} catch { fail(.writeLike) }
[opening, user, owner].compactMap { $0 }.forEach { $0.wipe() }
exit(0)
