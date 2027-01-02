import Foundation
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

/// Every pair of the set through the real pipeline with the fixtures. Opt-in:
/// `ZIVLET_MATRIX=subset` (PRs), `full` or `pdf`; `make matrix` sets it and uses the vendored ffmpeg.
@Suite("Pair matrix (opt-in: ZIVLET_MATRIX)", .enabled(if: MatrixEnvironment.isEnabled), .timeLimit(.minutes(5)))
struct MatrixTests {
    @Test(arguments: MatrixEnvironment.pairs)
    func convertsAndHasTheRightProperties(pair: ConversionPair) async throws {
        let rig = try await MatrixRig.shared()
        let availability = await rig.availability(pair)
        // No silent gate passes: with the vendored build every pair must be available.
        if rig.isVendored {
            #expect(availability == .available, "\(pair.testDescription) gated off with the vendored build")
        } else if availability != .available {
            withKnownIssue("this ffmpeg is not the vendored build: \(availability)") { Issue.record("gated off") }
            return
        }
        guard availability == .available else { return }
        if pair.source == .pdf { return try await Self.convertsPDF(pair, rig) }
        let output = try await rig.convert(pair, fixture: try await rig.fixture(pair.source))
        defer { output.discard() }
        #expect(output.url.pathExtension == FormatRegistry.standard.format(pair.target).canonicalExtension)
        try await PropertyChecks.verify(
            output, pair: pair, source: try await rig.fixtureFacts(pair.source), tools: rig.tools)
    }

    private static func convertsPDF(_ pair: ConversionPair, _ rig: MatrixRig) async throws {
        let folder = try TempDir(prefix: "zivlet-matrix-pdf")
        let output = try await rig.convert(pair, fixture: try PDFPairChecks.source(in: folder.url))
        defer { output.discard() }
        try PDFPairChecks.verify(output.url, target: pair.target)
    }
}
