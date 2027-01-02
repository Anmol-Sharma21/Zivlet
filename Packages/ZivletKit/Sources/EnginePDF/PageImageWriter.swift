import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import ZivletCore

/// Encodes a page's picture with ImageIO.
enum PageImageWriter {
    /// The standard JPG quality.
    static let quality = 0.85

    static func type(of format: FormatID) -> UTType? {
        switch format {
        case .jpg: .jpeg
        case .png: .png
        default: nil
        }
    }

    static func encoded(_ image: CGImage, as format: FormatID, dpi: Double) -> Data? {
        let data = NSMutableData()
        guard let type = type(of: format),
            let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)
        else { return nil }
        let properties: [CFString: Any] = [
            kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi,
            kCGImageDestinationLossyCompressionQuality: quality,
        ]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
