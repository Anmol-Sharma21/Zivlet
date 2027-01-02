import Foundation
import ZivletCore

/// Whether a file goes into a ZIP as it is or deflated: packed formats and bytes that do not shrink are stored.
public enum StoreHeuristic {
    /// How much of the file's start the decision looks at.
    public static let sampleBytes = 65_536
    /// Deflate is worth it when it saves at least this share of the sample.
    private static let worthwhileSaving = 0.05

    private static let packedFormats: Set<FormatID> = [
        .jpg, .heic, .png, .webp, .mp4, .mov, .m4a, .zip, .sevenZ, .docx, .xlsx, .pptx, .pdf,
    ]

    public static func shouldStore(name: String, sample: Data, registry: FormatRegistry = .standard) -> Bool {
        if let format = registry.formatID(fileName: name), packedFormats.contains(format) { return true }
        let start = Data(sample.prefix(sampleBytes))
        // Foundation's .zlib is raw Deflate, the method a ZIP uses. Without an answer, deflating is never wrong.
        guard !start.isEmpty, let deflated = try? (start as NSData).compressed(using: .zlib) else {
            return start.isEmpty
        }
        return Double(deflated.length) > Double(start.count) * (1 - worthwhileSaving)
    }
}
