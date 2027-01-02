import Testing
import ZivletCore

@testable import ZivletWheelCore

@Suite("What LOCK · UNLOCK says before the drop")
struct ProtectLabelTests {
    private static let provisional = ToolCatalog.standard.spec(.protect).wheelLabel

    @Test func theHintsNameTheLabel() {
        #expect(ProtectLabel.make([.plain]) == ProtectLabel(label: "LOCK", badge: nil))
        #expect(ProtectLabel.make([.plain, .plain]) == ProtectLabel(label: "LOCK", badge: nil))
        #expect(ProtectLabel.make([.encrypted, .encrypted]) == ProtectLabel(label: "UNLOCK", badge: nil))
        #expect(
            ProtectLabel.make([.plain, .encrypted, .plain])
                == ProtectLabel(label: Self.provisional, badge: "1 of 3"))
    }

    @Test func anythingUnknownKeepsTheProvisionalLabel() {
        #expect(ProtectLabel.make([]) == nil)
        #expect(ProtectLabel.make([.unknown]) == nil)
        #expect(ProtectLabel.make([.encrypted, .unknown]) == nil && ProtectLabel.make([.plain, .unknown]) == nil)
    }

    /// A slice under the pointer must not move, and its identity keeps the glass where it is.
    @Test func onlyTheWordsChange() throws {
        let before = SliceBuilder().content(for: .tools, items: [SelectionItem(.pdf), SelectionItem(.pdf)])
        for hints in [[EncryptionHint.plain], [.encrypted], [.plain, .encrypted]] {
            let label = try #require(ProtectLabel.make(hints))
            let after = before.labelling(label)
            #expect(after.slices.map(\.id) == before.slices.map(\.id))
            #expect(after.slices.map(\.target) == before.slices.map(\.target))
            #expect(after.slices.map(\.symbolName) == before.slices.map(\.symbolName))
            for (old, new) in zip(before.slices, after.slices) where old.target != .tool(.protect) {
                #expect(old == new)
            }
            let slice = try #require(after.slices.first { $0.target == .tool(.protect) })
            #expect(slice.label == label.label && slice.badge == label.badge)
            #expect(!after.slices.contains { $0.label.contains("PASSWORD") })
        }
        #expect(WheelContent.empty(.noItems).labelling(ProtectLabel(label: "LOCK", badge: nil)) == .empty(.noItems))
    }

    @Test func theHighlightStays() {
        let content = SliceBuilder().content(for: .tools, items: [SelectionItem(.pdf)])
        let model = WheelModel(
            mode: .tools, content: content, idleHubLabel: "a.pdf", hubIsCompact: true, highlighted: 1)
        let label = ProtectLabel(label: "UNLOCK", badge: nil)
        let refined = model.labelling(label)
        #expect(refined.highlighted == 1 && refined.hubLabel == "UNLOCK" && refined.hubIsCompact)
        #expect(refined.idleHubLabel == "a.pdf" && refined.mode == .tools)
    }
}
