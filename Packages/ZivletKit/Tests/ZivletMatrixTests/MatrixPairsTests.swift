import Testing
import ZivletCore
import ZivletEngineKit

@Suite("The matrix's pair set")
struct MatrixPairsTests {
    @Test func countsMatchTheBaseSetPlusSVGAndDNG() {
        let pairs = MatrixPairs.all
        #expect(pairs.count == 173)
        #expect(MatrixPairs.count(.raster) == 57 && MatrixPairs.count(.svg) == 8)
        #expect(MatrixPairs.count(.audio) == 56 && MatrixPairs.count(.video) == 42 && MatrixPairs.count(.gif) == 6)
        #expect(Set(pairs).count == pairs.count)
    }

    @Test func theBaseSetIsTheFullSetWithoutSVGDNGAndPDF() {
        #expect(MatrixPairs.phaseOne.count == 153)
        #expect(MatrixPairs.phaseOne.allSatisfy { ![.svg, .dng, .pdf].contains($0.source) })
    }

    @Test func theSubsetCoversEverySourceAndEveryTarget() {
        let subset = MatrixPairs.subset
        #expect(Set(subset.map(\.source)) == Set(MatrixPairs.all.map(\.source)))
        #expect(Set(subset.map(\.target)) == Set(MatrixPairs.all.map(\.target)))
        #expect(subset.count <= 50 && Set(subset).isSubset(of: Set(MatrixPairs.all)))
    }

    @Test func everySourceHasAFixture() {
        for source in Set(MatrixPairs.all.map(\.source)).subtracting([.pdf]) {
            #expect(MatrixFixtures.primary[source] != nil, "no fixture for \(source)")
        }
    }

    @Test func thePDFPairsAreTheOnesThePDFEngineConverts() {
        #expect(MatrixPairs.pdf.map(\.target) == [.jpg, .png, .txt, .md])
        #expect(Set(MatrixPairs.pdf) == ConversionPair.convertedFromPDF)
        #expect(MatrixEnvironment.pairs(for: "pdf") == MatrixPairs.pdf)
    }

    @Test func theEnvironmentSelectsNothingSubsetOrFull() {
        #expect(MatrixEnvironment.pairs(for: nil).isEmpty)
        #expect(MatrixEnvironment.pairs(for: "subset") == MatrixPairs.subset)
        #expect(MatrixEnvironment.pairs(for: "full") == MatrixPairs.all)
        #expect(MatrixEnvironment.pairs(for: "everything").isEmpty)
    }
}
