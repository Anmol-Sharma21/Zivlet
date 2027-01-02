import EngineVision

/// Zivlet's sentences for a text or code job that failed, the same in the app and in the command-line tool. A cancel
/// has none.
public enum ReadingErrorCopy {
    public static func sentence(_ error: TextError) -> String? {
        switch error {
        case .cancelled: nil
        case .unavailable: TextRecognitionCopy.unavailable
        case .copyingNotAllowed: "This PDF doesn't allow copying its text."
        case .pdfLocked: "This PDF is locked."
        case .unsupportedEncryption: "This PDF is locked in a way Zivlet can't open."
        case .engineCrashedOnInput: "This file made the engine crash."
        case .tooLarge: "This file is larger than Zivlet's safety limit."
        case .unreadable: "This file couldn't be read. It may be damaged."
        case .tooManyPages: "This PDF has more than \(PDFTextSource.pageLimit) pages."
        case .recognitionFailed: TextRecognitionCopy.failed
        case .tooManyFiles(let limit): "Copy Text reads up to \(limit) files at a time."
        }
    }

    public static func sentence(_ error: CodeError) -> String? {
        switch error {
        case .cancelled: nil
        case .unavailable: "Reading codes isn't available right now."
        case .engineCrashedOnInput: "This drop made the engine crash."
        case .tooManyFiles(let limit): "Read QR reads up to \(limit) files at a time."
        case .unreadable, .pdfLocked, .unsupportedEncryption, .tooManyPages, .tooLarge, .detectionFailed:
            reason(error).map { $0 + "." }
        }
    }

    /// One file's reason, short, for its line on a card or a note.
    public static func reason(_ error: CodeError) -> String? {
        switch error {
        case .unreadable: "This file couldn't be read"
        case .pdfLocked: "Needs a password"
        case .unsupportedEncryption: "Locked in a way Zivlet can't open"
        case .tooManyPages: "More than \(PDFTextSource.pageLimit) pages"
        case .tooLarge: "Larger than Zivlet's safety limit"
        case .detectionFailed: "Codes couldn't be read here"
        case .cancelled, .unavailable, .engineCrashedOnInput, .tooManyFiles: sentence(error)
        }
    }
}
