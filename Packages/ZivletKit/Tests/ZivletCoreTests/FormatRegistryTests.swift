import Testing

@testable import ZivletCore

@Suite("Format registry")
struct FormatRegistryTests {
    let registry = FormatRegistry.standard

    @Test func has60FormatsWith59InputsAnd39Outputs() {
        #expect(FormatID.allCases.count == 60)
        #expect(registry.formats.count == 60)
        #expect(registry.formats.filter(\.isInput).count == 59)
        #expect(registry.formats.filter(\.isOutput).count == 39)
    }

    @Test func inputOnlyAndOutputOnlySetsMatchSpec() {
        let inputOnly = Set(registry.formats.filter { $0.role == .inputOnly }.map(\.id))
        let outputOnly = Set(registry.formats.filter { $0.role == .outputOnly }.map(\.id))
        #expect(inputOnly == [.rar, .ppt, .xls, .rtf, .rtfd, .textClipping, .svg, .dng])
        #expect(outputOnly == [.html])
    }

    /// Archives Zivlet opens with EXTRACT but neither converts nor writes.
    @Test func thirteenArchivesAreToolInputsOnly() {
        let toolInputs = registry.formats.filter { $0.role == .toolInput }
        #expect(
            toolInputs.map(\.id) == [
                .sevenZ, .tbz2, .txz, .tzst, .tlz4, .bz2, .xz, .zst, .lz4, .iso, .cab, .lha, .cpio,
            ])
        for format in toolInputs {
            #expect(format.family == .archive && format.category == .archive, "\(format.id)")
            #expect(format.isInput && !format.isOutput && !format.isConversionSource, "\(format.id)")
        }
        #expect(registry.format(.rar).isConversionSource && registry.format(.zip).isConversionSource)
        #expect(!registry.format(.html).isConversionSource)
    }

    @Test(arguments: [
        ("a.7z", FormatID.sevenZ), ("a.tar.bz2", .tbz2), ("x.TBZ", .tbz2), ("x.tbz2", .tbz2), ("a.tar.xz", .txz),
        ("a.txz", .txz), ("a.tar.zst", .tzst), ("a.tzst", .tzst), ("a.TAR.LZ4", .tlz4), ("log.bz2", .bz2),
        ("log.xz", .xz), ("log.zst", .zst), ("log.lz4", .lz4), ("disc.iso", .iso), ("setup.CAB", .cab),
        ("a.lha", .lha), ("a.lzh", .lha), ("initrd.cpio", .cpio), ("a.tar.gz", .gz), ("a.tgz", .gz), ("log.gz", .gz),
        ("my.tar.report.xz", .xz),
    ])
    func archivesAreFoundByNameAndTarIsPartOfIt(name: String, expected: FormatID) {
        #expect(registry.formatID(fileName: name) == expected)
    }

    @Test func dngIsAPhotoWhoseFilesAreFoundByName() {
        let dng = registry.format(.dng)
        #expect(dng.family == .image && dng.category == .raster)
        #expect(dng.contentTypes == ["com.adobe.raw-image"])
        #expect(registry.formatID(fileName: "IMG_0001.DNG") == .dng)
    }

    @Test(arguments: FormatID.allCases)
    func everyFormatRoundTripsThroughItsCanonicalExtension(id: FormatID) {
        let format = registry.format(id)
        #expect(registry.formatID(fileName: "file.\(format.canonicalExtension)") == id)
        #expect(!format.contentTypes.isEmpty)
    }

    @Test func familiesFollowMixingRules() {
        #expect(registry.format(.gif).family == .video)
        #expect(registry.format(.pdf).family == .document)
        #expect(registry.format(.pptx).family == .document)
        #expect(registry.format(.svg).family == .image)
    }

    @Test func wheelLabelIsUppercaseExtensionExceptGzip() {
        #expect(registry.format(.jpg).wheelLabel == "JPG")
        #expect(registry.format(.textClipping).wheelLabel == "TEXTCLIPPING")
        #expect(registry.format(.gz).wheelLabel == "GZIP")
        #expect(registry.format(.sevenZ).wheelLabel == "7Z")
        #expect(registry.format(.tzst).wheelLabel == "TZST")
    }

    @Test(arguments: [
        ("a.TAR.GZ", FormatID?.some(.gz)), ("b.tgz", .gz), ("c.gz", .gz), ("x.JPEG", .jpg), ("y.jpe", .jpg),
        ("scan.TIF", .tiff), ("page.htm", .html), ("photo.heif", .heic), ("song.aif", .aiff),
        ("notes.markdown", .md), ("clip.textClipping", .textClipping), ("Report.Pages", .pages),
        ("my.file.name.png", .png), ("movie.M4V", .mp4), ("voice.oga", .ogg), ("v.opus", .opus),
        ("table.CSV", .csv), ("doc.rtfd", .rtfd), ("archive.tar", .tar), ("x.Rar", .rar),
        ("Plan.DOCM", .docx), ("letter.dotx", .docx), ("sheet.xlsm", .xlsx), ("budget.XLTX", .xlsx),
        ("big.xlsb", .xlsx), ("talk.pptm", .pptx), ("theme.Potx", .pptx), ("old.doc", nil),
    ])
    func resolvesEdgeFileNames(name: String, expected: FormatID?) {
        #expect(registry.formatID(fileName: name) == expected)
    }

    @Test(arguments: [".hidden", "noext", "trailingdot.", "a.b.", "", "a.unknown", ".png"])
    func unknownOrExtensionlessNamesReturnNil(name: String) {
        #expect(registry.formatID(fileName: name) == nil)
    }

    /// The variants' own types, as macOS names them, so a drag without a name is known too.
    @Test(arguments: [
        ("org.openxmlformats.wordprocessingml.document.macroenabled", FormatID.docx),
        ("org.openxmlformats.wordprocessingml.template", .docx),
        ("org.openxmlformats.spreadsheetml.sheet.macroenabled", .xlsx),
        ("org.openxmlformats.spreadsheetml.template", .xlsx),
        ("com.microsoft.excel.sheet.binary.macroenabled", .xlsx),
        ("org.openxmlformats.presentationml.presentation.macroenabled", .pptx),
        ("org.openxmlformats.presentationml.template", .pptx),
    ])
    func officeVariantsAreTheirMainFormat(type: String, expected: FormatID) {
        #expect(registry.formatID(contentType: type, fileName: "noext") == expected)
    }

    @Test func sharedContentTypeIsDisambiguatedByExtension() {
        #expect(registry.formatID(contentType: "org.xiph.ogg-audio", fileName: "a.opus") == .opus)
        #expect(registry.formatID(contentType: "org.xiph.ogg-audio", fileName: "a") == nil)
        #expect(registry.formatID(contentType: "public.png", fileName: "noext") == .png)
    }
}
