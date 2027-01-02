import Testing

@testable import ZivletCore

@Suite("Tools and actions catalog")
struct ToolCatalogTests {
    let tools = ToolCatalog.standard

    @Test func has29ToolsInCanonicalOrderEndingWithReadQRAndCopyText() {
        let wheelOrder: [ToolID] = [
            ToolID.shrink, .stripMetadata, .imageAdjust, .imageMarkup, .imageBackdrop, .imageCrop, .audioNormalize,
            .videoMute, .videoTrim, .pdfSplit, .pdfArrange, .archiveUnpack, .pdfFromImages, .pdfCombine, .protect,
            .videoCrop, .videoSpeed, .videoJoin, .videoFrameGrab, .videoClips, .audioWaveform,
            .audioTrim, .audioChannelMix, .imageCollage, .imageRedact, .videoRedact, .audioBleep, .qrScan, .copyText,
        ]
        #expect(ToolID.allCases.count == 29)
        #expect(tools.specs.map(\.id) == wheelOrder)
        #expect(Set(wheelOrder) == Set(ToolID.allCases))
        #expect(tools.specs.suffix(2).map(\.wheelLabel) == ["READ QR", "COPY TEXT"])
    }

    /// An instant slice for one or many images and PDFs, writing `<name> Text.txt` with ⌥.
    @Test func copyTextIsAnInstantMultiFileToolForImagesAndPDFs() {
        let spec = tools.spec(.copyText)
        #expect(spec.wheelLabel == "COPY TEXT" && spec.symbolName == "text.viewfinder")
        #expect(spec.presentation == .instant && spec.cardinality == .multiAllowed && spec.outputSuffix == "Text")
        #expect(spec.accepts == [.jpg, .png, .webp, .heic, .tiff, .avif, .bmp, .dng, .gif, .pdf])
    }

    /// One LOCK · UNLOCK slot, a window tool for one or many files. The
    /// label changes with the files without moving the slot.
    @Test func protectIsOneEditorSlotForPDFsOfficeFilesAndZIPs() {
        let spec = tools.spec(.protect)
        #expect(ToolID.protect.rawValue == "protect")
        #expect(spec.wheelLabel == "LOCK · UNLOCK" && spec.symbolName == "lock")
        #expect(spec.presentation == .editor && spec.cardinality == .multiAllowed && spec.outputSuffix == "Locked")
        #expect(spec.accepts == [.pdf, .docx, .xlsx, .pptx, .zip])
    }

    @Test func instantToolsAreTheSixWindowlessOnes() {
        let instant = Set(tools.specs.filter { $0.presentation == .instant }.map(\.id))
        #expect(instant == [.videoMute, .pdfSplit, .archiveUnpack, .pdfFromImages, .qrScan, .copyText])
    }

    @Test func multiOnlyToolsAreTheFourCombiningOnes() {
        let multiOnly = Set(tools.specs.filter { $0.cardinality == .multiOnly }.map(\.id))
        #expect(multiOnly == [.pdfFromImages, .pdfCombine, .videoJoin, .imageCollage])
    }

    @Test func multiFileListsOnlyContainMultiCapableTools() {
        for row in ToolCatalog.applicability {
            for tool in row.multi.map(\.id) { #expect(tools.spec(tool).cardinality != .single, "\(tool)") }
            for tool in row.single.map(\.id) { #expect(tools.spec(tool).cardinality != .multiOnly, "\(tool)") }
        }
    }

    @Test(arguments: [
        (
            [FormatID.jpg],
            [
                ToolID.copyText, .shrink, .stripMetadata, .imageAdjust, .imageMarkup, .imageBackdrop, .imageCrop,
                .imageRedact,
            ]
        ),
        ([.jpg, .jpg], [.copyText, .shrink, .stripMetadata, .imageCrop, .pdfFromImages, .imageCollage]),
        ([.svg], [.qrScan]),
        ([.svg, .svg], [.pdfFromImages, .imageCollage, .qrScan]),
        ([.avif], [.qrScan, .copyText]),
        ([.dng], [.qrScan, .copyText]),
        ([.bmp, .bmp], [.qrScan, .copyText]),
        ([.pdf], [.shrink, .protect, .stripMetadata, .pdfSplit, .pdfArrange, .copyText, .qrScan]),
        ([.pdf, .pdf], [.pdfCombine, .shrink, .protect, .stripMetadata, .pdfSplit, .copyText, .qrScan]),
        (
            [.wav],
            [
                .shrink, .stripMetadata, .audioNormalize, .audioWaveform, .audioTrim, .audioChannelMix,
                .audioBleep,
            ]
        ),
        ([.flac, .flac], [.shrink, .stripMetadata, .audioNormalize]),
        (
            [.mov],
            [
                .shrink, .stripMetadata, .videoMute, .videoTrim, .videoCrop, .videoSpeed,
                .videoFrameGrab, .videoClips, .videoRedact,
            ]
        ),
        ([.mp4, .mp4], [.shrink, .stripMetadata, .videoMute, .videoJoin]),
        ([.gif], [.stripMetadata, .qrScan, .copyText]),
        ([.gif, .gif], [.stripMetadata, .qrScan, .copyText]),
        ([.rar], [.archiveUnpack]),
        ([.zip], [.archiveUnpack, .protect]), ([.zip, .zip], [.archiveUnpack, .protect]),
        ([.ogg], []), ([.webm], []), ([.docx], [.protect]), ([.docx, .docx], [.protect]), ([.xlsx], [.protect]),
        ([.pptx], [.protect]), ([.srt], []),
    ])
    func perFormatToolLists(formats: [FormatID], expected: [ToolID]) {
        #expect(tools.tools(for: formats) == expected)
    }

    @Test(arguments: [
        ([FormatID.jpg, .png], [ToolID.copyText, .shrink, .stripMetadata, .imageCrop, .pdfFromImages, .imageCollage]),
        ([.jpg, .avif], [.copyText]),
        ([.jpg, .pdf], [.qrScan, .copyText]),
        ([.pdf, .png], [.qrScan, .copyText]),
        ([.gif, .png], [.qrScan, .copyText]),
        ([.jpg, .mp4], []),
        ([.mp4, .webm], []),
        ([.gif, .mov], [.stripMetadata]),
        ([.zip, .rar, .tar], [.archiveUnpack]),
        ([.docx, .pdf], [.protect]), ([.docx, .xlsx], [.protect]), ([.xlsx, .pdf, .pptx], [.protect]),
        ([.docx, .png], []), ([.docx, .zip], [.protect]),
        ([.sevenZ, .iso, .zip], [.archiveUnpack]),
        ([.zip, .pdf], [.protect]),
        ([.sevenZ, .pdf], []),
        ([], []),
    ])
    func mixedSelections(formats: [FormatID], expected: [ToolID]) {
        #expect(tools.tools(for: formats) == expected)
    }

    /// Every archive but ZIP has EXTRACT alone, for one file and for several.
    @Test(arguments: [
        FormatID.tar, .gz, .rar, .sevenZ, .tbz2, .txz, .tzst, .tlz4, .bz2, .xz, .zst, .lz4, .iso, .cab, .lha, .cpio,
    ])
    func anyArchiveOpensWithExtractOnly(format: FormatID) {
        #expect(tools.tools(for: [format]) == [.archiveUnpack])
        #expect(tools.tools(for: [format, format, format]) == [.archiveUnpack])
    }

    /// Changing a password is a mode of the Unlock sheet, never a slice of its own.
    @Test func changingAPasswordIsNotATool() {
        #expect(!tools.specs.contains { $0.wheelLabel.contains("PASSWORD") })
    }

    /// The new one comes last, so the others keep their places.
    @Test func actionsAreSevenInFixedOrder() {
        #expect(
            ActionID.allCases.map(\.wheelLabel) == ["AIRDROP", "BOX", "COPY", "MOVE", "COPY PATH", "TERMINAL", "LOCK"])
        #expect(ActionID.lock.rawValue == "lockArchive" && ActionID.lock.symbolName == "lock")
    }

    /// The Drop Box replaces Float: the stored raw value stays, the slice says BOX.
    @Test func theBoxSliceKeepsFloatsRawValue() {
        #expect(ActionID.pinFloating.rawValue == "pinFloating" && ActionID.pinFloating.symbolName == "tray.full")
    }
}
