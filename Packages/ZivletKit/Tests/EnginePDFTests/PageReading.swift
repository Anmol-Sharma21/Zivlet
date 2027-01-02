import CoreGraphics
import Foundation
import PDFKit
import Testing

/// The page's pixels, drawn as a viewer shows them.
func pixels(_ url: URL, page: Int) throws -> [UInt8] {
    let side = 100
    let page = try #require(PDFDocument(url: url)?.page(at: page))
    var bytes = [UInt8](repeating: 255, count: side * side * 4)
    try bytes.withUnsafeMutableBytes { buffer in
        let context = try #require(
            CGContext(
                data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        page.draw(with: .mediaBox, to: context)
    }
    return bytes
}

/// The annotation at `index` of a page, counted from 0.
func annotation(_ index: Int, of page: CGPDFDictionaryRef) -> CGPDFDictionaryRef? {
    var list: CGPDFArrayRef?
    var found: CGPDFDictionaryRef?
    guard CGPDFDictionaryGetArray(page, "Annots", &list), let list else { return nil }
    return CGPDFArrayGetDictionary(list, index, &found) ? found : nil
}

/// The dictionary under `key`.
func entry(_ key: String, of dictionary: CGPDFDictionaryRef) -> CGPDFDictionaryRef? {
    var found: CGPDFDictionaryRef?
    return CGPDFDictionaryGetDictionary(dictionary, key, &found) ? found : nil
}
