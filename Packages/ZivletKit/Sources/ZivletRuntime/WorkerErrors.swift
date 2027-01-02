import ZivletCore

/// What the app takes from the worker when a job fails. A taken-over worker chooses its answer, and the app
/// shows errors as its own words: so only the cases an engine in the worker can have pass, and with the app's own
/// detail, never the worker's text. That goes to the log, as private.
enum WorkerErrors {
    static let verifyDetail = "The converter's check of the result failed."
    static let writeDetail = "The converter could not write it."
    static let internalDetail = "The converter reported an internal error."

    static func accepted(_ error: JobError) -> JobError {
        switch error {
        case .pairNotSupported, .unsupportedInput, .alreadyEncrypted, .passwordRequired, .wrongPassword,
            .ownerPasswordNeeded, .unsupportedEncryption, .drmProtected, .integrityFailed, .engineMissing,
            .engineDamaged(.worker), .invalidDestination, .diskFull, .cancelled, .workerAccessDenied, .alreadyOptimal,
            .noTextFound, .recognitionUnavailable, .recognitionFailed, .permissionNeeded, .wrongPasswordForInput,
            .fitUnreachable, .nothingToExtract, .publishFailed:
            error
        case .routeUnavailable(let source, let target, _): .routeUnavailable(source, target, [])
        case .verificationFailed: .verificationFailed(verifyDetail)
        case .writeFailed, .permissionDenied: .writeFailed(writeDetail)
        case .engineDamaged, .processFailed, .crashed, .helperFailed, .stalled, .workerCrashed, .engineCrashedOnInput,
            .internalInvariant:
            .internalInvariant(internalDetail)
        }
    }
}
