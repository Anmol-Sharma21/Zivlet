import Foundation
import ZivletCore

/// What can be said of a locked Office file and a password, for `zivlet-office-probe`: a way to check files that
/// other programs made. It writes nothing.
public struct OfficeFileReport: Sendable, Equatable {
    /// `plain`, `agile`, `standard`, or why it is neither.
    public let kind: String
    /// True only once the file's own check of the password passed, false only when it failed; nil when it did not
    /// get that far.
    public let passwordOpens: Bool?
    /// Whether the HMAC matches or, in Office 2007 files, which have none, the ZIP inside is sound. Nil when that was
    /// not found out.
    public let contentIsSound: Bool?
    /// What went wrong, other than a wrong password or content that is not sound.
    public let failure: String?
    /// The length of the HMAC key as the file holds it, encrypted in whole blocks.
    public let hmacKeyBytes: Int?
    /// The field of 2.1.9 in the data spaces, which Zivlet writes as 0.
    public let encryptionBlockSize: Int?

    public var isSound: Bool { passwordOpens == true && contentIsSound == true && failure == nil }

    public init(of url: URL, password: JobSecret) {
        let result = OfficeProbe.classify(url)
        kind = "\(result)"
        guard result == .agile || result == .standard else {
            (passwordOpens, contentIsSound, failure, hmacKeyBytes, encryptionBlockSize) = (nil, nil, nil, nil, nil)
            return
        }
        do {
            let (reader, locked) = try Self.read(url)
            hmacKeyBytes = locked.hmacKeyBytes
            encryptionBlockSize = OfficeProbe.encryptionBlockSize(reader)
            (passwordOpens, contentIsSound, failure) = Self.opens(locked, password)
        } catch {
            (passwordOpens, contentIsSound, hmacKeyBytes, encryptionBlockSize) = (nil, nil, nil, nil)
            failure = error.logDescription
        }
    }

    private static func read(_ url: URL) throws(JobError) -> (CFBReader, LockedPackage) {
        try OfficeEngine.mapped { () throws(OfficeCryptoError) in
            let reader: CFBReader
            do throws(CFBError) {
                reader = try CFBReader(FileBytes(reading: url, limit: OfficeLimits.containerBytes))
            } catch {
                throw .container(error)
            }
            return (reader, try LockedPackage(reader))
        }
    }

    private static func opens(
        _ locked: LockedPackage, _ password: JobSecret
    ) -> (password: Bool?, content: Bool?, failure: String?) {
        var passed: Set<OpeningStep> = []
        do {
            _ = try OfficeRun.open(locked, with: password, { false }, passed: { passed.insert($0) })
            return (true, true, nil)
        } catch {
            let (password, content) = (passed.contains(.password), passed.contains(.content))
            if error == .wrongPassword { return (false, nil, nil) }
            if password, !content, error == .integrityFailed { return (true, false, nil) }
            return (password ? true : nil, content ? true : nil, error.logDescription)
        }
    }
}

/// Reads a password the way command line tools do: without showing it on a terminal, or as a line of the input.
public enum PasswordPrompt {
    private static let longest = 1_024

    /// Nil when there is none.
    public static func read(_ prompt: String) -> JobSecret? {
        let buffer = UnsafeMutableBufferPointer<CChar>.allocate(capacity: longest)
        defer {
            _ = memset_s(buffer.baseAddress, longest, 0, longest)
            buffer.deallocate()
        }
        buffer.initialize(repeating: 0)
        // With RPP_STDIN nothing is prompted and the echo stays on, even when the input is a terminal. So a person is
        // asked on the terminal itself, and only a pipe or a file is read as input.
        let source = isatty(STDIN_FILENO) == 1 ? RPP_ECHO_OFF | RPP_REQUIRE_TTY : RPP_STDIN
        guard let base = buffer.baseAddress, readpassphrase(prompt, base, longest, source) != nil
        else { return nil }
        let length = strnlen(base, longest)
        guard length > 0 else { return nil }
        return JobSecret(bytes: UnsafeRawBufferPointer(start: base, count: length))
    }
}
