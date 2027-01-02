import CoreGraphics
import Testing
import ZivletEngineKit

@Suite("A page's bitmap is the wanted DPI within the caps")
struct PageRasterScaleTests {
    @Test(arguments: [
        (CGSize(width: 612, height: 792), CGSize(width: 2550, height: 3300)),
        (CGSize(width: 3000, height: 2000), CGSize(width: 4898, height: 3265)),
        (CGSize(width: 10_000, height: 100), CGSize(width: 8192, height: 81)),
        (.zero, .zero), (CGSize(width: 10, height: 0), .zero), (CGSize(width: -5, height: 10), .zero),
    ])
    func theSizeAt300DPI(points: CGSize, pixels: CGSize) {
        #expect(PageRasterScale.pixelSize(points: points, dpi: 300) == pixels)
    }
}
