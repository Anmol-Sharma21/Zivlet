import Foundation
import ZivletCore
import ZivletEngineKit

/// LOCK · UNLOCK for a ZIP: a new archive with the same entries, locked, open, or with another password. It is
/// written in one pass, so nothing that was locked is ever on the disk in the open but the output of an unlock.
extension ArchiveEngine {
    /// How one kind of work reads and writes.
    struct Passwords {
        /// Opens the source.
        let input: JobSecret?
        /// Locks the output.
        let lock: LibArchiveWriter.Lock?
        /// A file the password does not open is left out and counted, instead of ending the job.
        var leavesOthersOut = false
    }

    /// What the spec means for this ZIP, or why it cannot be done. Everything that can be known from the headers and the
    /// passwords' shape is refused here, before anything is written.
    static func work(_ spec: ProtectSpec, on facts: ArchiveFacts, secrets: JobSecrets?) throws(JobError)
        -> ArchiveStage.Work
    {
        let work: ArchiveStage.Work
        switch spec.mode {
        case .lock:
            guard !facts.isLocked else { throw .alreadyEncrypted }
            guard facts.filledCount > 0 else { throw .unsupportedInput(.nothingToLock) }
            work = .lock(spec.cipher)
        case .unlock, .changePassword:
            guard facts.isLocked else { throw .unsupportedInput(.notLocked) }
            work = spec.mode == .unlock ? .unlock : .change(spec.cipher)
        }
        _ = try passwords(for: work, secrets)
        return work
    }

    static func passwords(for work: ArchiveStage.Work, _ secrets: JobSecrets?) throws(JobError) -> Passwords {
        switch work {
        case .convert, .extract: Passwords(input: secrets?.input, lock: nil)
        case .lock(let cipher): Passwords(input: nil, lock: try lock(secrets, cipher))
        case .unlock: Passwords(input: try required(secrets?.input), lock: nil, leavesOthersOut: true)
        case .change(let cipher): Passwords(input: try required(secrets?.input), lock: try lock(secrets, cipher))
        }
    }

    /// Old tools disagree about the bytes of any other character, so a weak lock takes ASCII only.
    private static func lock(_ secrets: JobSecrets?, _ cipher: ZipCipher) throws(JobError) -> LibArchiveWriter.Lock {
        let password = try required(secrets?.newUser)
        guard cipher == .aes256 || password.withBytes({ $0.allSatisfy { $0 < 0x80 } }) else {
            throw .unsupportedInput(.badPassword)
        }
        return LibArchiveWriter.Lock(password: password, cipher: cipher)
    }

    private static func required(_ secret: JobSecret?) throws(JobError) -> JobSecret {
        guard let secret else { throw .passwordRequired }
        return secret
    }
}
