import ZivletCore

/// What the reader's and writer's errors are to a job.
extension OfficeEngine {
    static func jobError(_ error: OfficeCryptoError) -> JobError {
        switch error {
        case .cancelled: .cancelled
        case .wrongPassword: .wrongPassword
        case .integrityFailed: .integrityFailed
        case .unsupported, .certificateOnly: .unsupportedEncryption
        case .damaged, .notWholeBlocks: .unsupportedInput(.officeDamaged)
        case .tooLarge: .unsupportedInput(.officeTooLarge)
        case .container(let error): jobError(error)
        case .cipher, .noRandomBytes: .writeFailed(writeMessage)
        }
    }

    static func jobError(_ error: CFBError) -> JobError {
        switch error {
        case .cancelled: .cancelled
        case .noSpace: .diskFull
        case .unwritable: .writeFailed(writeMessage)
        case .unreadable: .unsupportedInput(.unreadable)
        case .tooLarge: .unsupportedInput(.officeTooLarge)
        case .notCompoundFile: .unsupportedInput(.contentMismatch)
        default: .unsupportedInput(.officeDamaged)
        }
    }

    /// Runs `body` with its errors as a job's.
    static func mapped<Result>(_ body: () throws(OfficeCryptoError) -> Result) throws(JobError) -> Result {
        do { return try body() } catch { throw jobError(error) }
    }
}
