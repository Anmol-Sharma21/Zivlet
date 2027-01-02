import Testing

@testable import ZivletCore

@Suite("Conversion catalog")
struct ConversionCatalogTests {
    let catalog = ConversionCatalog.standard
    let registry = FormatRegistry.standard

    @Test func has283Pairs() {
        #expect(catalog.pairs.count == 283)
        #expect(Set(catalog.pairs).count == 283)
    }

    @Test(arguments: [
        (FormatCategory.raster, 57), (.svg, 8), (.audio, 56), (.video, 42), (.gif, 6), (.pdf, 9),
        (.document, 65), (.slides, 6), (.spreadsheet, 21), (.subtitle, 4), (.archive, 9),
    ])
    func pairCountPerCategory(category: FormatCategory, expected: Int) {
        #expect(catalog.pairCount(in: category) == expected)
    }

    @Test func everyConversionSourceHasARowAndOtherFormatsHaveNone() {
        let sources = Set(catalog.pairs.map(\.source))
        #expect(sources.count == 46)
        #expect(sources == Set(registry.formats.filter(\.isConversionSource).map(\.id)))
        #expect(catalog.targets(for: .html).isEmpty)
        #expect(registry.formats.filter { $0.role == .toolInput }.allSatisfy { catalog.targets(for: $0.id).isEmpty })
    }

    @Test func targetsAreExactlyThe39OutputFormats() {
        #expect(catalog.distinctTargets.count == 39)
        #expect(catalog.distinctTargets == Set(registry.formats.filter(\.isOutput).map(\.id)))
    }

    @Test func noSelfPairsAndNoInputOnlyTargets() {
        for pair in catalog.pairs {
            #expect(pair.source != pair.target)
            #expect(registry.format(pair.target).isOutput, "\(pair.target) is input-only")
        }
    }

    @Test func petalOrderMatchesSpecSamples() {
        #expect(catalog.targets(for: .png) == [.jpg, .webp, .heic, .tiff, .avif, .bmp, .pdf])
        #expect(catalog.targets(for: .wav) == [.mp3, .m4a, .flac, .ogg, .opus, .aiff, .wma])
        #expect(catalog.targets(for: .txt).suffix(2) == [.jpg, .png])
        #expect(catalog.targets(for: .docx).suffix(2) == [.png, .jpg])
        #expect(catalog.targets(for: .rar) == [.zip, .tar, .gz])
    }

    @Test func maxPetalCountIsNine() {
        let maxCount = FormatID.allCases.map { catalog.targets(for: $0).count }.max()
        #expect(maxCount == 9)
    }
}
