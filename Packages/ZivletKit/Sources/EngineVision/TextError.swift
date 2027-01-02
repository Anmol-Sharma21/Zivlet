/// Why text could not be read. Codable so it crosses from the worker; carries no user copy.
public enum TextError: Error, Sendable, Equatable, Codable {
    case cancelled
    /// Both Vision requests failed; the detail is Vision's own description, for the log only.
    case recognitionFailed(String)
    /// The file could not be opened as an image or a PDF.
    case unreadable
    /// The PDF's permissions refuse text extraction.
    case copyingNotAllowed
    /// The PDF needs a password.
    case pdfLocked
    /// The PDF is locked for the holders of a certificate, or by something Zivlet does not know; no password opens it.
    case unsupportedEncryption
    /// More pages than the limit (`PDFTextSource.pageLimit`).
    case tooManyPages(Int)
    /// An image header above the decode limit (`ImageTextSource.maximumHeaderPixels`).
    case tooLarge
    /// No worker, or one without text recognition: Vision never runs in the app.
    case unavailable
    /// The worker ended twice while reading this drop.
    case engineCrashedOnInput
    /// More files in one drop than the limit (`TextJob.maximumInputs`), which it carries.
    case tooManyFiles(limit: Int)
}

extension TextError {
    /// The case for the log: never Vision's own description, which may name a file.
    public var logDescription: String {
        switch self {
        case .cancelled: "cancelled"
        case .recognitionFailed: "recognitionFailed"
        case .unreadable: "unreadable"
        case .copyingNotAllowed: "copyingNotAllowed"
        case .pdfLocked: "pdfLocked"
        case .unsupportedEncryption: "unsupportedEncryption"
        case .tooManyPages(let count): "tooManyPages(\(count))"
        case .tooLarge: "tooLarge"
        case .unavailable: "unavailable"
        case .engineCrashedOnInput: "engineCrashedOnInput"
        case .tooManyFiles(let limit): "tooManyFiles(\(limit))"
        }
    }

    /// Whether the error belongs to one file, so the rest of a drop goes on without it; a cancel, a missing engine
    /// and a crashing worker stop the whole job.
    public var isPerFile: Bool {
        switch self {
        case .cancelled, .unavailable, .engineCrashedOnInput, .tooManyFiles: false
        case .recognitionFailed, .unreadable, .copyingNotAllowed, .pdfLocked, .unsupportedEncryption, .tooManyPages,
            .tooLarge:
            true
        }
    }
}
