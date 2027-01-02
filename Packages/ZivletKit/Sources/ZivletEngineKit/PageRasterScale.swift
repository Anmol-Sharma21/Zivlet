import CoreGraphics

/// The bitmap a PDF page is drawn into: the wanted DPI, scaled down so that the longest side is at most 8192 px
/// and the area at most 16 MP, like the image decode limits. One formula for recognition, Read QR and PDF to pictures.
public enum PageRasterScale {
    public static let maximumSide: CGFloat = 8192
    public static let maximumPixels: CGFloat = 16_000_000

    /// Pixels per point for a page of `points`, or 0 for a page without a size.
    public static func scale(points: CGSize, dpi: CGFloat) -> CGFloat {
        guard points.width > 0, points.height > 0 else { return 0 }
        let bySide = maximumSide / max(points.width, points.height)
        let byArea = (maximumPixels / (points.width * points.height)).squareRoot()
        return min(dpi / 72, bySide, byArea)
    }

    public static func pixelSize(points: CGSize, dpi: CGFloat) -> CGSize {
        let scale = scale(points: points, dpi: dpi)
        return CGSize(width: (points.width * scale).rounded(.down), height: (points.height * scale).rounded(.down))
    }
}
