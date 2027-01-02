/// Why an input was refused. Raw values are stable for JSON.
public enum InputRejection: String, Sendable, Codable, Equatable {
    /// Not a local regular file with a safe absolute path.
    case notAFile
    /// The file could not be opened or read.
    case unreadable
    /// The extension names no known format.
    case unknownFormat
    /// The contents are not what the extension says (for example a playlist named `.mp4`).
    case contentMismatch
    case noAudioTrack
    case noVideoTrack
    /// Above a safety limit (pixel count, probe size).
    case tooLarge
    /// An archive that writes far more than its size explains.
    case archiveBomb
    /// An archive with more than `ArchiveLimits.maxEntries` items.
    case tooManyEntries
    /// An archive that cannot be read, or one with nothing in it.
    case archiveDamaged
    /// One volume of a set without the others.
    case missingParts
    /// A PDF above the input size limit.
    case pdfTooLarge
    /// A PDF past a parser or page limit: nesting, filters, containers.
    case pdfTooComplex
    /// A PDF qpdf cannot read, or one with too many warnings to write from.
    case pdfDamaged
    /// Split got a PDF with one page.
    case singlePage
    /// Merge got fewer than 2 or more than 100 PDFs.
    case inputCount
    /// Split's ranges do not fit this PDF; the window names the reason while they are typed.
    case badPageRange
    /// More pages than a tool draws or writes.
    case tooManyPages
    /// A password outside 1…127 UTF-8 bytes, or more passwords than a job takes.
    case badPassword
    /// An Office file above the size limit.
    case officeTooLarge
    /// A compound file or encryption data Zivlet's reader refuses.
    case officeDamaged
    /// Unlock or Change got a file or an archive without a password.
    case notLocked
    /// Lock on an archive with no contents to encrypt: only folders, links and empty files.
    case nothingToLock
    /// The password opens other files of the ZIP, but not this one.
    case damagedOrOtherPassword
    /// A file in the ZIP is packed with a method that is not built in, such as Deflate64.
    case unsupportedCompression
    /// A file in the archive has a name that no text can be made of, and a new archive would lose the file.
    case unreadableName
}

/// The one error taxonomy. Carries no user copy; `JobErrorCopy` maps cases to sentences.
/// Every engine and runtime failure is converted to a case here, so nothing is swallowed or stringly typed.
public enum JobError: Error, Sendable, Equatable, Codable {
    // input
    case pairNotSupported(FormatID, FormatID)
    case unsupportedInput(InputRejection)
    /// LOCK · UNLOCK's Lock got a file that already has encryption: it is left as it is.
    case alreadyEncrypted
    /// A conversion got a locked file without its password.
    case passwordRequired
    /// The password (in each of its Unicode forms) opens the file neither as user nor as owner.
    case wrongPassword
    /// The password opens the file but may not lift its restrictions: the owner password is needed.
    case ownerPasswordNeeded
    /// Certificate-based or unknown encryption, which Zivlet cannot open.
    case unsupportedEncryption
    /// Rights management (IRM), which no password opens.
    case drmProtected
    /// The password is right, but the file is not the one that was locked.
    case integrityFailed
    // environment
    /// The route exists but this machine's engine lacks what it needs (an encoder, a filter, a renderer).
    case routeUnavailable(FormatID, FormatID, [String])
    case engineMissing(EngineID)
    /// A bundled helper failed its code-signature check: modified, unsigned or outside the app.
    case engineDamaged(EngineID)
    case invalidDestination
    case permissionDenied(folder: String)
    case diskFull
    // execution
    case processFailed(status: Int32, stderrTail: String)
    case crashed(signal: Int32)
    /// A helper that exists could not be started or waited on (EMFILE, EAGAIN, ECHILD): not a missing engine.
    case helperFailed(errno: Int32)
    /// The helper made no progress for its watchdog limit and was stopped.
    case stalled
    case cancelled
    /// The worker process ended while this job's step was in flight; the job is retried once.
    case workerCrashed
    /// The sandboxed worker could not be given the file, or the job's folder. It is never read another way.
    case workerAccessDenied
    /// The worker ended twice while running this file: the file is the likely cause, so it is not tried again.
    case engineCrashedOnInput
    // outcome
    case verificationFailed(String)
    /// Compress made nothing smaller, so nothing was saved.
    case alreadyOptimal
    /// A PDF without text on any page, so no text file was saved.
    case noTextFound
    case recognitionUnavailable
    case recognitionFailed
    /// A PDF tool needs the owner password of `JobRequest.inputs[input]`, or a file that grants `need`.
    case permissionNeeded(PDFPermissionNeed, input: Int)
    /// The password for `JobRequest.inputs[index]` of a merge does not open it.
    case wrongPasswordForInput(Int)
    /// Even the strongest compression stays over the target size.
    case fitUnreachable(target: Int64, smallest: Int64)
    /// Every item of an archive was left out, for the reasons counted; the archive itself may be fine.
    case nothingToExtract(SkippedItems)
    /// The engine could not write its output (an encoder or Quartz failure that is not the input's fault).
    case writeFailed(String)
    case publishFailed(errno: Int32)
    /// A bug: an invariant Zivlet relies on did not hold.
    case internalInvariant(String)
}
