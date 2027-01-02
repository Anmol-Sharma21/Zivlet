import EngineVision
import Foundation
import OCRTestSupport
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import EnginePDF

/// A scan to TXT through real Vision on this Mac (`make ocr-check`). Opt-in: the first call compiles a model.
@Suite("A scanned PDF becomes text through Vision", .serialized, .enabled(if: OCRFixtures.realVisionEnabled))
struct PDFTextConversionOCRTests {
    @Test(arguments: [PDFFixtures.Kind.scan, .hindi])
    func aScanAndADevanagariLayerAreRead(kind: PDFFixtures.Kind) async throws {
        let rig = try PDFToolRig(target: .txt)
        let source = try PDFFixtures.render(kind, into: rig.dir.url)
        let output = try await rig.run(.convert(.txt), source, languages: ["hi-Deva", "en-Latn"]).output
        let text = try String(contentsOf: output.url, encoding: .utf8)
        let cer = CharacterErrorRate.cer(reference: try PDFFixtures.text(of: kind), hypothesis: text)
        #expect(cer <= 0.01, "\(kind): \(text)")
    }
}
