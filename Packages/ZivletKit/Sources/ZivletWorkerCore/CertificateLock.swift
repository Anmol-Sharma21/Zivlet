import EngineVision
import Foundation
import ZivletCore
import ZivletEngineKit
import ZivletIPC

typealias PreflightReader = any PDFInspecting

/// A reader of PDFs for which qpdf's pre-flight looks at each file before PDFKit opens it. PDFKit opens one that is
/// locked for the holders of a certificate as if it were not locked, and shows blank pages.
protocol InspectingReader {
    var inspector: PreflightReader? { get set }
}

extension TextReader: InspectingReader {}
extension CodeReading: InspectingReader {}

extension InspectingReader {
    func inspecting(with inspector: PreflightReader?) -> Self {
        var copy = self
        copy.inspector = inspector
        return copy
    }

    /// Whether `url` is a PDF that no password opens: locked with certificates, or by something Zivlet does not know.
    /// A file the pre-flight cannot read is left to the reader and its own words.
    func isLockedForOthers(_ url: URL) async -> Bool {
        guard let inspector, ImageTextSource.isPDF(url), case .success(let facts) = await inspector.preflight(url)
        else { return false }
        return facts.encryption == .publicKey || facts.encryption == .unknown
    }
}
