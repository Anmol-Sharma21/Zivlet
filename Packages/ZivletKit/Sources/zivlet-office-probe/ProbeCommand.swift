import EngineOfficeCrypto
import Foundation
import ZivletCore

/// Why the tool stopped, in words for the person at the command line.
struct ProbeFailure: Error {
    let message: String
    let status: Int32

    static let usage = ProbeFailure(message: ProbeCommand.usage, status: 2)
    static let noPassword = ProbeFailure(message: "zivlet-office-probe: no password was given", status: 2)

    static func job(_ error: JobError) -> ProbeFailure {
        ProbeFailure(message: "zivlet-office-probe: \(error.logDescription)", status: 1)
    }
}

/// What the command line asks for.
enum ProbeCommand {
    case check(URL)
    case compare(URL, plain: URL)
    case lock(URL, to: URL)
    case unlock(URL, to: URL)
    case makeFixtures(URL)

    static let usage = """
        usage: zivlet-office-probe lock <file> <new file>       locks a copy of the file
               zivlet-office-probe unlock <file> <new file>     writes the file without its password
               zivlet-office-probe check <file>                 says whether the password opens it
               zivlet-office-probe check <file> --expect-plain <file>
                                       also compares what is inside, and tries a second password that must not open it
               zivlet-office-probe make-fixtures <folder>       writes files to try; the password locks Legacy.docx
        Passwords are asked for, or read as lines of standard input; they never go into an argument.
        """

    init(_ arguments: [String]) throws(ProbeFailure) {
        let files = arguments.dropFirst().map { URL(filePath: $0) }
        switch (arguments.first, arguments.count) {
        case ("check", 2): self = .check(files[0])
        case ("check", 4) where arguments[2] == "--expect-plain": self = .compare(files[0], plain: files[2])
        case ("lock", 3): self = .lock(files[0], to: files[1])
        case ("unlock", 3): self = .unlock(files[0], to: files[1])
        case ("make-fixtures", 2): self = .makeFixtures(files[0])
        default: throw .usage
        }
    }

    /// True when all is well.
    func run() async throws -> Bool {
        switch self {
        case .check(let file):
            return Self.report(file, try Self.password("Password: "))
        case .compare(let file, let plain):
            return try await Self.compare(file, plain)
        case .lock(let file, let output):
            try await ProbeJob.run(.lock(nil), file, to: output, JobSecrets(newUser: try Self.newPassword()))
        case .unlock(let file, let output):
            try await ProbeJob.run(.unlock, file, to: output, JobSecrets(input: try Self.password("Password: ")))
        case .makeFixtures(let folder):
            try ProbeFixtures.write(to: folder, legacyPassword: try Self.password("Password for Legacy.docx: "))
        }
        return true
    }

    private static func password(_ prompt: String) throws(ProbeFailure) -> JobSecret {
        guard let password = PasswordPrompt.read(prompt) else { throw .noPassword }
        return password
    }

    /// A person types it twice: a slip would look like a file no program can open.
    private static func newPassword() throws(ProbeFailure) -> JobSecret {
        let password = try password("New password: ")
        guard isatty(STDIN_FILENO) == 1 else { return password }
        let again = try Self.password("The same again: ")
        // `==` says whether two secrets are one object.
        guard password.withBytes({ typed in again.withBytes { typed.elementsEqual($0) } }) else {
            throw ProbeFailure(message: "zivlet-office-probe: the two passwords differ", status: 2)
        }
        return password
    }

    private static func compare(_ file: URL, _ plain: URL) async throws -> Bool {
        let right = try password("Password: ")
        let wrong = try password("A wrong password: ")
        guard report(file, right) else { return false }
        let isRefused = OfficeFileReport(of: file, password: wrong).passwordOpens == false
        say("wrong password refused: \(word(isRefused))")
        let isSame = try await ProbeJob.opened(file, JobSecrets(input: right)) {
            FileManager.default.contentsEqual(atPath: $0.path, andPath: plain.path)
        }
        say("content is the expected file: \(word(isSame))")
        return isRefused && isSame
    }

    private static func report(_ file: URL, _ password: JobSecret) -> Bool {
        let report = OfficeFileReport(of: file, password: password)
        say("kind: \(report.kind)")
        say("password opens it: \(word(report.passwordOpens))")
        say("\(report.kind == "standard" ? "ZIP inside is sound" : "HMAC matches"): \(word(report.contentIsSound))")
        if let failure = report.failure { say("failed: \(failure)") }
        say("HMAC key length: \(report.hmacKeyBytes.map(String.init) ?? "none")")
        say("EncryptionBlockSize: \(report.encryptionBlockSize.map(String.init) ?? "none")")
        return report.isSound
    }

    private static func word(_ answer: Bool?) -> String { answer.map { $0 ? "yes" : "no" } ?? "not checked" }
}
