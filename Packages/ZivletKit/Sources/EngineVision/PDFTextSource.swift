import Foundation
import PDFKit
import ZivletCore
import ZivletEngineKit

/// The text of a PDF, page by page. A locked file opens with its job's password; still
/// locked, or opened by a password without the copy permission, it is refused. A page's text layer is used when it is
/// usable and has no Devanagari: PDFKit returns Devanagari in visual order, so those pages, scans and damaged
/// layers are rendered at 300 DPI and recognised. Opening the file, reading a layer and drawing a page run under the
/// watchdog; recognition does not. Cancellation is checked between pages; progress is pages done over
/// pages.
public enum PDFTextSource {
    public static let pageLimit = PDFLimits.maxRenderingPages

    public static func read(
        _ url: URL, recognizer: any TextRecognizing, languages: [LanguageTag], pageLimit: Int = pageLimit,
        password: JobSecret? = nil, watchdog: PDFWatchdog = .off, progress: @Sendable (Double) -> Void
    ) async throws(TextError) -> [RecognizedPage] {
        let bytes = PDFLimits.size(of: url)
        let document = try open(url, pageLimit: pageLimit, password: password, watchdog: watchdog)
        var pages: [RecognizedPage] = []
        for index in 0..<document.pageCount {
            if Task.isCancelled { throw .cancelled }
            guard let page = document.page(at: index) else { throw .unreadable }
            pages.append(
                try await read(page, of: bytes, recognizer: recognizer, languages: languages, watchdog: watchdog))
            progress(Double(index + 1) / Double(document.pageCount))
        }
        return pages
    }

    static func open(
        _ url: URL, pageLimit: Int, password: JobSecret? = nil, watchdog: PDFWatchdog = .off
    ) throws(TextError) -> PDFDocument {
        guard PDFLimits.allows(fileAt: url) else { throw .tooLarge }
        guard let document = LockedPDF.open(url, password: password, watchdog: watchdog) else { throw .unreadable }
        guard !document.isLocked else { throw .pdfLocked }
        guard LockedPDF.mayCopy(document) else { throw .copyingNotAllowed }
        guard document.pageCount <= pageLimit else { throw .tooManyPages(document.pageCount) }
        return document
    }

    /// One page of a file of `bytes`.
    static func read(
        _ page: PDFPage, of bytes: Int64, recognizer: any TextRecognizing, languages: [LanguageTag],
        watchdog: PDFWatchdog
    ) async throws(TextError) -> RecognizedPage {
        let layer = normalizedLayer(watchdog.guarding(inputBytes: bytes) { page.string ?? "" })
        let devanagari = layer.unicodeScalars.contains { (0x0900...0x097F).contains($0.value) }
        if UsableText.isUsable(layer) && !devanagari { return RecognizedPage(text: layer) }
        let image = try watchdog.guarding(inputBytes: bytes) { () throws(TextError) in try PageRenderer.render(page) }
        // Outside the watchdog: a first recognition compiles its model for minutes, and other PDF steps go on.
        return try await recognizer.recognize(image, languages: languages)
    }

    /// CRLF and CR become LF.
    public static func normalizedLayer(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }
}
