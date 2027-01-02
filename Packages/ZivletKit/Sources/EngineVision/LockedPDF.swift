import Foundation
import PDFKit
import ZivletCore
import ZivletEngineKit

/// Opens a PDF for Copy Text, Read QR or a conversion with the password its job carries, in the
/// worker only. The password is tried as typed, then in NFC and NFD, silently; one that opens nothing leaves the file
/// locked, so the app asks again. PDFKit takes a `String`, which cannot be wiped (best effort).
public enum LockedPDF {
    /// The document, unlocked when it was locked and the password opens it; still locked otherwise. A file that opens
    /// without a password but forbids copying is given the password too: it may be the owner's.
    public static func open(_ url: URL, password: JobSecret?, watchdog: PDFWatchdog = .off) -> PDFDocument? {
        // PDFKit reads the file here, and a document is not Sendable, so it leaves the guarded step in a box.
        let box = watchdog.guarding(inputBytes: PDFLimits.size(of: url)) { Box(open(url, password)) }
        return box.document
    }

    private struct Box: @unchecked Sendable {
        let document: PDFDocument?
        init(_ document: PDFDocument?) { self.document = document }
    }

    private static func open(_ url: URL, _ password: JobSecret?) -> PDFDocument? {
        guard let document = PDFDocument(url: url) else { return nil }
        guard document.isLocked || !mayCopy(document), let password,
            let typed = password.withBytes({ String(bytes: $0, encoding: .utf8) })
        else { return document }
        for form in PasswordRules.variants(typed) where document.unlock(withPassword: form) { break }
        return document
    }

    /// Copying text needs the copy permission, unless the owner password opened the file.
    public static func mayCopy(_ document: PDFDocument) -> Bool {
        document.allowsCopying || document.permissionsStatus == .owner
    }
}
