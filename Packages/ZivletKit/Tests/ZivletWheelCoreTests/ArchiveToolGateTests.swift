import Testing
import ZivletCore

@testable import ZivletWheelCore

/// No build offers a tool that does nothing: what runs on archives is listed once, and grows with Z10 and Z13.
@Suite("Archive tools wait for their engine")
struct ArchiveToolGateTests {
    private static let archives = FormatID.allCases.filter { FormatRegistry.standard.format($0).family == .archive }

    private func tools(_ formats: FormatID..., builder: SliceBuilder = SliceBuilder()) -> WheelContent {
        builder.content(for: .tools, items: formats.map { SelectionItem($0) })
    }

    @Test func everyArchiveCanBeExtractedAndAZipLockedToo() {
        #expect(Self.archives.count == 17)
        for format in Self.archives where format != .zip {
            #expect(tools(format).slices.map(\.id) == ["tools.archiveUnpack"])
            #expect(tools(format, format).slices.map(\.id) == ["tools.archiveUnpack"])
        }
        for content in [tools(.zip), tools(.zip, .zip)] {
            #expect(content.slices.map(\.id) == ["tools.archiveUnpack", "tools.protect"])
        }
        #expect(tools(.zip, .pdf).slices.map(\.id) == ["tools.protect"])
        #expect(tools(.zip, .sevenZ).slices.map(\.id) == ["tools.archiveUnpack"])
    }

    /// The trigger must not open the Tools wheel for them when the tool is not built.
    @Test func theModesFollow() {
        let builder = SliceBuilder()
        #expect(SliceBuilder(archiveTools: []).acceptedModes(items: [SelectionItem(.sevenZ)]) == [.actions])
        #expect(builder.acceptedModes(items: [SelectionItem(.sevenZ)]).contains(.tools))
        #expect(builder.acceptedModes(items: [SelectionItem(.pdf)]).contains(.tools))
    }

    @Test func aBuiltToolComesBackInItsPlace() {
        let extract = SliceBuilder(archiveTools: [.archiveUnpack])
        #expect(tools(.sevenZ, builder: extract).slices.map(\.id) == ["tools.archiveUnpack"])
        #expect(tools(.zip, builder: extract).slices.map(\.id) == ["tools.archiveUnpack"])
        #expect(tools(.zip, .pdf, builder: extract) == .empty(.noTools(nil)))
        let both = SliceBuilder(archiveTools: [.archiveUnpack, .protect])
        #expect(tools(.zip, builder: both).slices.map(\.id) == ["tools.archiveUnpack", "tools.protect"])
        #expect(tools(.zip, .pdf, builder: both).slices.map(\.id) == ["tools.protect"])
    }

    @Test func otherFilesKeepEveryTool() {
        for format in FormatID.allCases where !Self.archives.contains(format) {
            let all = ToolCatalog.standard.tools(for: [format])
            #expect(tools(format).slices.map(\.target) == all.prefix(WheelLimits.maxSlots).map { .tool($0) })
        }
    }
}
