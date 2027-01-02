import Darwin
import EngineTestSupport
import Foundation
import TestSupport
import Testing
import ZivletCore

@testable import ZivletCLIKit

@Suite("Files as they are typed")
struct InputResolverTests {
    private func resolve(_ typed: String, in dir: URL, _ scratch: ScratchFolder = ScratchFolder())
        -> Result<InputFile, InputProblem>
    { InputResolver.resolve(typed, in: dir, scratch: scratch) }

    @Test func aRelativeNameIsReadFromTheCurrentFolderThroughItsRealPath() throws {
        let dir = try TempDir()
        try dir.file("sub/a.txt")
        let real = dir.url.resolvingSymlinksInPath()
        let input = try resolve("sub/../sub/a.txt", in: dir.url).get()
        #expect(input.typed == "sub/../sub/a.txt" && !input.isCopy)
        #expect(input.url.path == real.path + "/sub/a.txt" || input.url.path == "/private" + real.path + "/sub/a.txt")
        #expect(input.folder == input.url.deletingLastPathComponent())
    }

    @Test func whatIsNotThereIsSaidPlainly() throws {
        let dir = try TempDir()
        #expect(resolve("no.png", in: dir.url) == .failure(InputProblem(message: "There is no such file.")))
        #expect(resolve("no/a.png", in: dir.url) == .failure(InputProblem(message: "There is no such file.")))
    }

    @Test func aLinkIsNotFollowed() throws {
        let dir = try TempDir()
        let target = try dir.file("a.png")
        try FileManager.default.createSymbolicLink(at: dir.url.appending(path: "link.png"), withDestinationURL: target)
        #expect(
            resolve("link.png", in: dir.url)
                == .failure(InputProblem(message: "This is a link. Name the file it points to.")))
    }

    @Test func aFolderIsNotAFile() throws {
        let dir = try TempDir()
        try dir.folder("box")
        #expect(resolve("box", in: dir.url) == .failure(InputProblem(message: "This is a folder, not a file.")))
    }

    @Test func aNameWithALineBreakIsReadFromAPrivateCopyAndTheOriginalStays() throws {
        let dir = try TempDir()
        let original = try dir.file("two\nlines\u{1B}.txt", "body")
        let scratch = ScratchFolder()
        let input = try resolve("two\nlines\u{1B}.txt", in: dir.url, scratch).get()
        #expect(input.isCopy && input.url.lastPathComponent == "two-lines-.txt")
        #expect(input.folder.lastPathComponent == dir.url.lastPathComponent)
        #expect(try String(contentsOf: input.url, encoding: .utf8) == "body")
        var info = stat()
        #expect(stat(try scratch.url().path, &info) == 0 && info.st_mode & 0o777 == 0o700)
        scratch.remove()
        #expect(!FileManager.default.fileExists(atPath: input.url.path))
        #expect(FileManager.default.fileExists(atPath: original.path))
    }

    @Test func theCopyOfALockedFileCanBeRemovedAndTheOriginalStaysLocked() throws {
        let dir = try TempDir()
        let original = try dir.file("two\nlines.txt", "body")
        #expect(chflags(original.path, UInt32(UF_IMMUTABLE)) == 0)
        defer { chflags(original.path, 0) }
        let scratch = ScratchFolder()
        let input = try resolve("two\nlines.txt", in: dir.url, scratch).get()
        scratch.remove()
        #expect(!FileManager.default.fileExists(atPath: input.url.path))
        chflags(input.url.path, 0)  // nothing of this test may outlive it
        var info = stat()
        #expect(stat(original.path, &info) == 0 && info.st_flags & UInt32(UF_IMMUTABLE) != 0)
    }

    @Test func twoOddNamesThatCleanToTheSameOneStayApart() throws {
        let dir = try TempDir()
        try dir.file("a\n.txt", "1")
        try dir.file("a\t.txt", "2")
        let scratch = ScratchFolder()
        defer { scratch.remove() }
        let (first, second) = (
            try resolve("a\n.txt", in: dir.url, scratch).get(), try resolve("a\t.txt", in: dir.url, scratch).get()
        )
        #expect(first.url != second.url)
        #expect(try String(contentsOf: second.url, encoding: .utf8) == "2")
    }
}

@Suite("A password from stdin or the terminal", .serialized)
struct PasswordSourceTests {
    private func piped(_ text: String) async throws -> Result<String, PasswordProblem> {
        let pipe = Pipe()
        try pipe.fileHandleForWriting.write(contentsOf: Data(text.utf8))
        try pipe.fileHandleForWriting.close()
        do throws(PasswordProblem) {
            let secret = try await PipedPassword(descriptor: pipe.fileHandleForReading.fileDescriptor).read("")
            return .success(secret.withBytes { String(decoding: $0, as: UTF8.self) })
        } catch {
            return .failure(error)
        }
    }

    @Test func theFirstLineIsThePassword() async throws {
        #expect(try await piped("pass word\nmore\n") == .success("pass word"))
        #expect(try await piped("no newline") == .success("no newline"))
        #expect(try await piped("naïve\r\n") == .success("naïve"))
        #expect(
            try await piped(String(repeating: "x", count: 127) + "\n") == .success(String(repeating: "x", count: 127)))
    }

    @Test func nothingAndTooMuchAreRefused() async throws {
        #expect(try await piped("\n") == .failure(.empty))
        #expect(try await piped("") == .failure(.empty))
        #expect(try await piped(String(repeating: "x", count: 128)) == .failure(.tooLong))
    }

    /// A terminal of the test's own: what is written to `master` is what a person types.
    private func terminal() throws -> (master: Int32, slave: Int32, path: String) {
        var (master, slave): (Int32, Int32) = (0, 0)
        var name = [CChar](repeating: 0, count: 128)
        #expect(openpty(&master, &slave, &name, nil, nil) == 0)
        return (master, slave, String(decoding: name.prefix { $0 != 0 }.map(UInt8.init), as: UTF8.self))
    }

    private func echoes(_ descriptor: Int32) -> Bool {
        var settings = termios()
        return tcgetattr(descriptor, &settings) == 0 && settings.c_lflag & tcflag_t(ECHO) != 0
    }

    private func shown(_ master: Int32) -> String {
        _ = fcntl(master, F_SETFL, O_NONBLOCK)
        var buffer = [UInt8](repeating: 0, count: 512)
        let count = read(master, &buffer, buffer.count)
        return String(decoding: buffer.prefix(max(0, count)), as: UTF8.self)
    }

    @Test func typingDoesNotShowAndTheTerminalIsPutBack() async throws {
        let (master, slave, path) = try terminal()
        defer { _ = (close(master), close(slave)) }
        let asking = Task { try await TerminalPassword(path: path, cancellation: Cancellation()).read("Password: ") }
        for _ in 0..<500 where echoes(slave) { try await Task.sleep(for: .milliseconds(2)) }
        #expect(!echoes(slave))
        _ = "hunter2\n".withCString { write(master, $0, 8) }
        let secret = try await asking.value
        #expect(secret.withBytes { String(decoding: $0, as: UTF8.self) } == "hunter2")
        #expect(echoes(slave))
        let screen = shown(master)
        #expect(screen.hasPrefix("Password: ") && !screen.contains("hunter2"))
    }

    @Test func ctrlCEndsThePromptAndPutsTheTerminalBack() async throws {
        let (master, slave, path) = try terminal()
        defer { _ = (close(master), close(slave)) }
        let cancellation = Cancellation()
        let asking = Task { try await TerminalPassword(path: path, cancellation: cancellation).read("Password: ") }
        for _ in 0..<500 where echoes(slave) { try await Task.sleep(for: .milliseconds(2)) }
        cancellation.cancel()
        await #expect(throws: PasswordProblem.cancelled) { try await asking.value }
        #expect(echoes(slave))
    }

    @Test func aStopPutsTheTerminalBackAndGoingOnSilencesItAgain() async throws {
        let (master, slave, path) = try terminal()
        defer { _ = (close(master), close(slave)) }
        let asking = Task { try await TerminalPassword(path: path, cancellation: Cancellation()).read("Password: ") }
        for _ in 0..<500 where echoes(slave) { try await Task.sleep(for: .milliseconds(2)) }
        SilentTerminal.showTyping()
        #expect(echoes(slave))
        _ = shown(master)
        SilentTerminal.hideTyping()
        #expect(!echoes(slave))
        #expect(shown(master) == "Password: ")
        _ = "hunter2\n".withCString { write(master, $0, 8) }
        let secret = try await asking.value
        #expect(secret.withBytes { String(decoding: $0, as: UTF8.self) } == "hunter2")
        SilentTerminal.hideTyping()
        #expect(echoes(slave))
    }
}

@Suite("Scratch folders left behind")
struct ScratchSweepTests {
    /// The process ID of a process that has ended.
    private func gone() throws -> pid_t {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/true")
        try process.run()
        process.waitUntilExit()
        return process.processIdentifier
    }

    @Test func onlyFoldersOfProcessesThatAreGoneAreSwept() throws {
        let dir = try TempDir()
        let dead = try ScratchFolder(parent: dir.url, owner: gone()).url()
        let mine = try ScratchFolder(parent: dir.url, owner: getpid()).url()
        let other = try ScratchFolder(parent: dir.url, owner: 1).url()
        let unrelated = try dir.folder("zivlet-cli-notes")
        let target = try dir.folder("target")
        try dir.file("target/kept.txt")
        let link = dir.url.appending(path: try "zivlet-cli-\(gone())-" + UUID().uuidString)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        ScratchFolder.sweep(in: dir.url)
        let exists = { FileManager.default.fileExists(atPath: $0) }
        #expect(!exists(dead.path))
        #expect(exists(mine.path) && exists(other.path) && exists(unrelated.path))
        #expect(exists(link.path) && exists(target.path + "/kept.txt"))
    }

    @Test func aProcessThatMustEndRemovesItsOwnOnly() throws {
        let dir = try TempDir()
        let mine = try ScratchFolder(parent: dir.url, owner: getpid()).url()
        let other = try ScratchFolder(parent: dir.url, owner: 1).url()
        ScratchFolder.removeOwn(in: dir.url)
        #expect(!FileManager.default.fileExists(atPath: mine.path))
        #expect(FileManager.default.fileExists(atPath: other.path))
    }
}

@Suite("Messages are as safe as names")
struct PrinterTests {
    @Test func escapesInAMessageAreSpelledOut() throws {
        let dir = try TempDir()
        let file = try dir.file("err.txt")
        let handle = try FileHandle(forWritingTo: file)
        let printer = CommandPrinter(
            console: Console(out: handle.fileDescriptor, err: handle.fileDescriptor))
        printer.note("a\u{1B}.png", "No \u{1B}[2J\nway.")
        _ = printer.usage(UsageError("No \u{1B}[2J folder."), json: false)
        #expect(
            try String(contentsOf: file, encoding: .utf8)
                == #"a\u{1B}.png: No \u{1B}[2J\nway."# + "\n" + #"zivlet: No \u{1B}[2J folder."# + "\n")
    }
}

@Suite("Printing survives a reader that goes away")
struct ConsoleTests {
    @Test func aClosedPipeEndsThePrintingOnly() {
        signal(SIGPIPE, SIG_IGN)
        var ends: [Int32] = [0, 0]
        #expect(pipe(&ends) == 0)
        close(ends[0])
        let console = Console(out: ends[1], err: ends[1])
        console.print(String(repeating: "x", count: 100_000))
        console.print("more")
        #expect(console.loss == .readerGone)
        close(ends[1])
    }

    @Test func aFailedWriteIsNotTakenForAReaderThatLeft() {
        let console = Console(out: -1, err: -1)
        console.print("x")
        #expect(console.loss == .failed)
    }

    @Test func aSlowReaderGetsEverything() async throws {
        var ends: [Int32] = [0, 0]
        #expect(pipe(&ends) == 0)
        _ = fcntl(ends[1], F_SETFL, O_NONBLOCK)
        let reader = FileHandle(fileDescriptor: ends[0], closeOnDealloc: true)
        let all = Task.detached { try reader.readToEnd()?.count }
        let console = Console(out: ends[1], err: ends[1])
        await Task.detached { console.print(String(repeating: "x", count: 500_000)) }.value
        close(ends[1])
        #expect(try await all.value == 500_000)
    }
}

@Suite("A cancel reaches everything once")
struct CancellationTests {
    @Test func actionsRunOnceAndLateOnesAtOnce() {
        let count = Counter()
        let cancellation = Cancellation()
        cancellation.onCancel { _ = count.increment() }
        cancellation.cancel()
        cancellation.cancel()
        #expect(count.value == 1 && cancellation.isCancelled)
        cancellation.onCancel { _ = count.increment() }
        #expect(count.value == 2)
    }
}
