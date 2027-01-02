import Foundation
import Testing
import ZivletCore
import ZivletEngineKit

@Suite("Office stages")
struct OfficeStageTests {
    @Test(arguments: [OfficeStage.Mode.lock, .unlock, .change], [OfficeProtection.plain, .agile, .standard])
    func aPlanWithAnOfficeStageRoundTrips(_ mode: OfficeStage.Mode, _ input: OfficeProtection) throws {
        let stage = OfficeStage(source: URL(filePath: "/a/Report.docx"), mode: mode, input: input)
        let plan = try ExecutionPlan(
            engine: .office, stages: [.office(stage)], stageWeights: [1], lanes: [.cpu], outputFormat: .docx,
            stagedFile: URL(filePath: "/a/.zivlet-1/staged.docx"))
        let back = try JSONDecoder().decode(ExecutionPlan.self, from: JSONEncoder().encode(plan))
        #expect(back == plan)
        #expect(back.stages.first?.office == stage)
        #expect(
            back.stages.first?.pdf == nil
                && Stage.ffmpeg(FFmpegStage(argv: [], expectedDurationMicros: nil)).office == nil)
    }

    @Test func officeFilesAreLockedInPlaceAndNeverConverted() {
        #expect(ConversionPair.protectOffice.count == 3)
        for pair in ConversionPair.protectOffice {
            #expect(pair.source == pair.target && ProtectFamily(format: pair.source) == .office)
            #expect(!ConversionCatalog.standard.pairs.contains(pair))
        }
    }
}
