import Darwin
import Foundation
import ZivletCore

/// One sentence for the HUD and, optionally, the technical detail behind "Show details".
public struct ErrorCopy: Sendable, Equatable {
    public let message: String
    public let detail: String?

    public init(_ message: String, detail: String? = nil) {
        self.message = message
        self.detail = detail
    }
}

/// User copy for every `JobError` case. Zivlet's own wording. It lives in the runtime until the
/// ZivletUI module and its string catalog exist.
public enum JobErrorCopy {
    static let stderrLines = 12

    /// `fileName` is the input's, where the kind of file decides the sentence.
    public static func copy(
        for error: JobError, registry: FormatRegistry = .standard, fileName: String? = nil
    ) -> ErrorCopy {
        func label(_ format: FormatID) -> String { registry.format(format).wheelLabel }
        switch error {
        case .pairNotSupported(let source, let target):
            return ErrorCopy("Zivlet can't convert \(label(source)) files to \(label(target)).")
        case .unsupportedInput(.notLocked) where isArchive(fileName, registry):
            return ErrorCopy("This archive has no password.")
        case .unsupportedInput(let reason):
            return ErrorCopy(input(reason))
        case .alreadyEncrypted:
            return ErrorCopy("Already locked: left as it is.")
        case .passwordRequired:
            return ErrorCopy("This file needs its password.")
        case .wrongPassword:
            return ErrorCopy("That password didn't work.")
        case .ownerPasswordNeeded:
            return ErrorCopy("This file has restrictions. Enter the owner password to remove them.")
        case .unsupportedEncryption where isArchive(fileName, registry):
            return ErrorCopy("Zivlet can't open this kind of encrypted archive. The Unarchiver or Keka can.")
        case .unsupportedEncryption:
            return ErrorCopy("This file uses certificate-based or very old encryption Zivlet can't open.")
        case .drmProtected:
            return ErrorCopy("This file uses rights management (IRM) and can't be unlocked.")
        case .integrityFailed:
            return ErrorCopy("The file is damaged or was changed after it was locked.")
        case .routeUnavailable(_, let target, let missing):
            return ErrorCopy(
                "Converting to \(label(target)) isn't available on this Mac yet.",
                detail: missing.isEmpty ? nil : "Missing: \(missing.joined(separator: ", ")).")
        default:
            return pdfTool(error) ?? environment(error) ?? outcome(error)
        }
    }

    private static func isArchive(_ fileName: String?, _ registry: FormatRegistry) -> Bool {
        fileName.flatMap(registry.formatID(fileName:)).map { registry.format($0).family == .archive } ?? false
    }

    private static func input(_ reason: InputRejection) -> String {
        switch reason {
        case .notAFile: "This item isn't a file Zivlet can convert."
        case .unreadable: "This file couldn't be read. It may be damaged."
        case .unknownFormat: "Zivlet doesn't recognise this kind of file."
        case .contentMismatch: "This file's contents don't match its extension."
        case .noAudioTrack: "This file has no audio to convert."
        case .noVideoTrack: "This file has no video to convert."
        case .tooLarge: "This file is larger than Zivlet's safety limit."
        case .archiveBomb: "This archive expands unusually (possible archive bomb)."
        case .tooManyEntries: "This archive has more than 100,000 items."
        case .archiveDamaged: "This archive is damaged or empty."
        case .missingParts: "This archive needs all its parts. Drop them together."
        case .pdfTooLarge: "This PDF is larger than 512 MB."
        case .pdfTooComplex: "This PDF is too complex to open safely."
        case .pdfDamaged: "This PDF is damaged."
        case .singlePage: PageRangeError.singlePage.message
        case .inputCount: "Merge takes 2 to 100 PDFs."
        case .badPageRange: "The pages you typed don't fit this PDF."
        case .tooManyPages: "That's more pages than Zivlet can work through in one go."
        case .badPassword: "Use a password of 127 bytes or fewer."
        case .officeTooLarge: "This file is larger than 128 MB."
        case .officeDamaged: "This Office file is damaged."
        case .notLocked: "This file isn't locked."
        case .nothingToLock: "There are no files to lock in here."
        case .damagedOrOtherPassword: "A file in this archive is damaged or has another password."
        case .unsupportedCompression: "This ZIP uses a compression method Zivlet can't read."
        case .unreadableName: "A file in this archive has a name Zivlet can't read. Extract saves the other files."
        }
    }

    /// How the PDF tools end when the file, and not Zivlet, is the reason.
    private static func pdfTool(_ error: JobError) -> ErrorCopy? {
        switch error {
        case .wrongPasswordForInput: ErrorCopy("That password didn't work.")
        case .permissionNeeded(.allPermissions, _): ErrorCopy("This PDF can't be merged without its owner password.")
        case .permissionNeeded(.assemble, _): ErrorCopy("This PDF can't be split without its owner password.")
        case .permissionNeeded(.extract, _): ErrorCopy("This PDF doesn't allow copying without its owner password.")
        case .alreadyOptimal: ErrorCopy("Already optimal: left as it is.")
        case .fitUnreachable(let target, let smallest):
            ErrorCopy("Zivlet can't get this PDF under \(size(target)); the smallest it made was \(size(smallest)).")
        case .noTextFound: ErrorCopy(TextRecognitionCopy.noText + ".")
        case .recognitionUnavailable: ErrorCopy(TextRecognitionCopy.unavailable)
        case .recognitionFailed: ErrorCopy(TextRecognitionCopy.failed)
        default: nil
        }
    }

    private static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private static func environment(_ error: JobError) -> ErrorCopy? {
        switch error {
        case .engineMissing(.media): ErrorCopy("Zivlet's media engine wasn't found.", detail: mediaEngineHint)
        case .engineMissing(.image): ErrorCopy("Zivlet's image engine isn't available.")
        case .engineDamaged(.media): ErrorCopy("Zivlet's media engine is damaged. Reinstall Zivlet to fix it.")
        case .engineDamaged(.image): ErrorCopy("Zivlet's image engine is damaged. Reinstall Zivlet to fix it.")
        case .engineMissing(.worker): ErrorCopy("Zivlet's converter isn't available.")
        case .engineDamaged(.worker), .engineDamaged(.pdf), .engineDamaged(.office), .engineDamaged(.archive):
            ErrorCopy("Zivlet's converter is damaged. Reinstall Zivlet.")
        case .engineMissing(.pdf):
            ErrorCopy("PDF tools need Zivlet's converter, which isn't available. Restart Zivlet.")
        case .engineMissing(.office):
            ErrorCopy("Office file tools need Zivlet's converter, which isn't available. Restart Zivlet.")
        case .engineMissing(.archive):
            ErrorCopy("Archive tools need Zivlet's converter, which isn't available. Restart Zivlet.")
        case .engineMissing(.vision), .engineDamaged(.vision): ErrorCopy(TextRecognitionCopy.unavailable)
        case .invalidDestination: ErrorCopy("The folder for the result isn't available any more.")
        case .permissionDenied(let folder):
            ErrorCopy(
                "macOS didn't allow saving in “\(URL(fileURLWithPath: folder).lastPathComponent)”.",
                detail: "Allow access in System Settings › Privacy & Security.")
        case .diskFull: ErrorCopy("There isn't enough free disk space.")
        default: nil
        }
    }

    /// Only Debug builds name the developer tool folders, so a Release binary holds no Homebrew path.
    static var mediaEngineHint: String {
        #if DEBUG
            "Developer builds look in ZIVLET_FFMPEG_DIR, /opt/homebrew/bin and /usr/local/bin."
        #else
            "Reinstalling Zivlet restores it."
        #endif
    }

    private static func outcome(_ error: JobError) -> ErrorCopy {
        switch error {
        case .processFailed(let status, let tail):
            ErrorCopy("The conversion failed.", detail: "Exit status \(status).\n" + lastLines(tail))
        case .crashed(let signal): ErrorCopy("The converter stopped unexpectedly.", detail: "Signal \(signal).")
        case .helperFailed(let code): ErrorCopy("Zivlet couldn't start its converter.", detail: helperDetail(code))
        case .stalled:
            ErrorCopy("The converter stopped making progress, so Zivlet stopped it.", detail: "No progress for 60 s.")
        case .cancelled: ErrorCopy("Cancelled.")
        case .workerCrashed: ErrorCopy("The converter stopped unexpectedly.")
        case .workerAccessDenied:
            ErrorCopy("Zivlet couldn't give its converter access to this file. Restart Zivlet and try again.")
        case .engineCrashedOnInput:
            ErrorCopy(
                "This file made the engine crash.", detail: "Zivlet tried it twice. Other files were not affected.")
        case .verificationFailed(let detail):
            ErrorCopy("The result didn't pass checks and wasn't saved.", detail: detail)
        case .nothingToExtract(let skipped): ErrorCopy(SkippedItemsCopy.nothingExtracted(skipped))
        case .writeFailed(let detail): ErrorCopy("The converted file couldn't be written.", detail: detail)
        case .publishFailed(let code):
            ErrorCopy("The result couldn't be saved.", detail: String(cString: strerror(code)))
        case .internalInvariant(let detail): ErrorCopy("Something went wrong inside Zivlet.", detail: detail)
        default: ErrorCopy("Something went wrong inside Zivlet.", detail: String(describing: error))
        }
    }

    /// Running out of descriptors or processes is something the user can act on; other errnos are shown as is.
    static func helperDetail(_ code: Int32) -> String {
        switch code {
        case EMFILE, ENFILE, EAGAIN: "Too many conversions are running. Try fewer files at once."
        default: String(cString: strerror(code)) + "."
        }
    }

    static func lastLines(_ text: String) -> String {
        text.split(separator: "\n").suffix(stderrLines).joined(separator: "\n")
    }
}
