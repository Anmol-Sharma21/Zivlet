import CoreGraphics
import EngineVision
import PDFKit
import ZivletEngineKit

/// Draws one PDF page as Preview shows it, for a picture of it: its crop box at 300 DPI within
/// `PageRasterScale`'s caps, turned as the page says, in sRGB, with filled fields, stamps and comments.
enum PDFPageRasterizer {
    static let dpi: CGFloat = 300

    /// The pixels `page` is drawn into, and the DPI that makes of them.
    static func size(of page: PDFPage) -> (pixels: CGSize, dpi: Double) {
        let points = PageRenderer.points(of: page)
        return (
            PageRasterScale.pixelSize(points: points, dpi: dpi),
            Double(PageRasterScale.scale(points: points, dpi: dpi) * 72)
        )
    }

    /// `isOpaque`: on white, for a format without transparency; on nothing otherwise. Nil for a page without a size.
    static func draw(_ page: PDFPage, isOpaque: Bool) -> CGImage? {
        let (points, pixels) = (PageRenderer.points(of: page), size(of: page).pixels)
        let alpha = isOpaque ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast
        guard pixels.width >= 1, pixels.height >= 1, let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: Int(pixels.width), height: Int(pixels.height), bitsPerComponent: 8, bytesPerRow: 0,
                space: space, bitmapInfo: alpha.rawValue)
        else { return nil }
        if isOpaque {
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(origin: .zero, size: pixels))
        }
        context.scaleBy(x: pixels.width / points.width, y: pixels.height / points.height)
        page.draw(with: .cropBox, to: context)
        return context.makeImage()
    }
}
