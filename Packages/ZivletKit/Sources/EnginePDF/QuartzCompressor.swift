import Darwin
import Foundation
import Quartz
import ZivletCore

/// Redraws a PDF with its pictures as smaller JPEGs, through PDFKit and a Quartz filter made at run
/// time: text and vectors stay what they are. Its output always goes through qpdf next, which is why
/// `Scripts/check-pdf-writes.sh` names this file.
enum QuartzCompressor {
    /// How sharp the pictures stay, at the size they are placed on the page, and how hard the JPEGs are compressed.
    struct Setting: Equatable {
        let dpi: Int
        /// 0…1.
        let quality: Double

        static let light = Setting(dpi: 220, quality: 0.85)
        static let balanced = Setting(dpi: 150, quality: 0.7)
        static let strong = Setting(dpi: 110, quality: 0.5)
    }

    /// The source, the password that opens it, how small, and the file to make.
    typealias Redraw = @Sendable (URL, JobSecret?, Setting, URL) throws(PDFEngineError) -> Void

    private static let filterOption = PDFDocumentWriteOption(rawValue: "QuartzFilter")
    /// The longest side of a picture in pixels; past any page Zivlet opens, so the DPI alone decides.
    private static let maxPixels = 20_000

    /// Writes `source` to `output`, where nothing may be. `password` must be one PDFKit can use, and PDFKit may keep it
    /// on the output; the string made of it cannot be wiped (best effort).
    static func write(
        _ source: URL, password: JobSecret?, _ setting: Setting, to output: URL
    ) throws(PDFEngineError) {
        var info = stat()
        guard lstat(output.path, &info) != 0 else { throw .outputExists }
        let written = autoreleasepool { () -> Bool in
            guard let document = open(source, password), let filter = QuartzFilter(properties: properties(setting))
            else { return false }
            return document.write(to: output, withOptions: [filterOption: filter])
        }
        guard written else {
            unlink(output.path)
            throw .internalFailure
        }
    }

    private static func open(_ source: URL, _ password: JobSecret?) -> PDFDocument? {
        guard let document = PDFDocument(url: source) else { return nil }
        guard let text = password?.withBytes({ String(bytes: $0, encoding: .utf8) }) else {
            return document.isLocked ? nil : document
        }
        return document.unlock(withPassword: text) ? document : nil
    }

    /// The shape of macOS's own "Reduce File Size" filter.
    private static func properties(_ setting: Setting) -> [String: Any] {
        let scale: [String: Any] = [
            "ImageResolution": setting.dpi, "ImageScaleInterpolate": true, "ImageSizeMax": maxPixels,
            "ImageSizeMin": 0,
        ]
        let images: [String: Any] = [
            "ImageCompression": "ImageJPEGCompress", "Compression Quality": setting.quality,
            "ImageScaleSettings": scale,
        ]
        return [
            "Name": "Zivlet Compress", "FilterType": 1, "Domains": ["Applications": true],
            "FilterData": ["ColorSettings": ["ImageSettings": images]],
        ]
    }
}
