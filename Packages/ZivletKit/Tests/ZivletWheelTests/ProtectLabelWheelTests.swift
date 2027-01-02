import AppKit
import Synchronization
import Testing
import ZivletCore
import ZivletTrigger
import ZivletWheelCore

@testable import ZivletWheel

/// Answers for every file under a pretend home folder, each name once it is let through.
nonisolated private final class GatedReader: ProbeFileReading {
    private let state = Mutex<(open: Set<String>, reads: Int)>(([], 0))
    var reads: Int { state.withLock { $0.reads } }

    func letThrough(_ name: String) { state.withLock { _ = $0.open.insert(name) } }

    func facts(of url: URL) -> ProbeFacts? {
        let deadline = ContinuousClock.now + .seconds(10)
        while !state.withLock({ $0.open.contains(url.lastPathComponent) }), ContinuousClock.now < deadline {
            usleep(1_000)
        }
        return ProbeFacts(
            isRegularFile: true, isOnHomeVolume: true, isLocalVolume: true, isDataless: false, isUbiquitous: false,
            size: 1)
    }

    /// "locked" files have the trailer of a locked PDF.
    func read(_ url: URL, head: Int, tail: Int) -> ProbeBytes? {
        state.withLock { $0.reads += 1 }
        let lock = url.lastPathComponent.hasPrefix("locked") ? "/Encrypt 5 0 R" : ""
        let file = Array("xref\ntrailer\n<</Size 8\(lock)>>\nstartxref\n0\n%%EOF".utf8)
        return ProbeBytes(head: [], tail: file, size: Int64(file.count))
    }
}

@Suite("LOCK · UNLOCK says which while the files are over the wheel", .serialized)
@MainActor
struct ProtectLabelWheelTests {
    private let reader = GatedReader()
    private let controller: WheelController
    private let feedback = FakeFeedback()

    init() {
        let policy = PreDropProbePolicy(home: URL(fileURLWithPath: "/Users/me", isDirectory: true))
        controller = WheelController(
            reader: DragPayloadReader(pasteboard: .withUniqueName()), feedback: feedback,
            screens: { [WheelRig.screen] }, appearance: { Fixtures.appearance },
            labelProbe: ProtectLabelProbe(policy: policy, reader: reader))
    }

    private func payload(_ names: [String], folder: String = "/Users/me/work/") -> DragPayload {
        DragPayload(
            changeCount: 1, urls: names.map { URL(fileURLWithPath: folder + $0) },
            items: names.map { _ in SelectionItem(.pdf) },
            hubItems: names.map { HubItem(name: $0, format: .pdf, kind: .file, byteCount: 1) })
    }

    private func show(_ payload: DragPayload, _ mode: WheelMode = .tools) {
        controller.show(mode, at: Point2D(x: 700, y: 400), payload: payload)
    }

    private var slice: WheelSlice? { controller.store.model?.slices.first { $0.target == .tool(.protect) } }

    @Test func theLabelChangesInPlaceUnderThePointer() async throws {
        show(payload(["locked.pdf"]))
        let before = try #require(controller.store.model)
        let slot = try #require(before.slices.firstIndex { $0.target == .tool(.protect) })
        #expect(slice?.label == "LOCK · UNLOCK")
        controller.store.pointer(.slot(slot))
        let (presentation, ticks) = (controller.store.presentation, feedback.events)
        reader.letThrough("locked.pdf")
        #expect(try await eventually { slice?.label == "UNLOCK" })
        let after = try #require(controller.store.model)
        #expect(after.slices.map(\.id) == before.slices.map(\.id) && after.highlighted == slot)
        #expect(after.hubLabel == "UNLOCK" && after.dropTarget == .tool(.protect))
        #expect(controller.store.presentation == presentation && feedback.events == ticks)
        controller.hide()
    }

    @Test func someLockedFilesAreCounted() async throws {
        let names = ["a.pdf", "locked.pdf", "b.pdf"]
        names.forEach(reader.letThrough)
        show(payload(names))
        #expect(try await eventually { slice?.badge == "1 of 3" })
        #expect(slice?.label == "LOCK · UNLOCK")
        controller.hide()
    }

    @Test func switchingToToolsAsksToo() async throws {
        reader.letThrough("a.pdf")
        show(payload(["a.pdf"]), .convert)
        try await Task.sleep(for: .milliseconds(50))
        #expect(reader.reads == 0, "no other wheel has the slice")
        controller.apply(.switchTo(.tools))
        #expect(try await eventually { slice?.label == "LOCK" })
        controller.hide()
    }

    /// A slow answer about the last drag must not label this one.
    @Test func anAnswerForAnotherDragIsDropped() async throws {
        show(payload(["locked.pdf"]))
        show(payload(["a.pdf"]))
        reader.letThrough("a.pdf")
        #expect(try await eventually { slice?.label == "LOCK" })
        reader.letThrough("locked.pdf")
        try await Task.sleep(for: .milliseconds(100))
        #expect(slice?.label == "LOCK")
        controller.hide()
    }

    @Test func protectedPlacesKeepTheLabelAndAreNotRead() async throws {
        reader.letThrough("a.pdf")
        show(payload(["a.pdf"], folder: "/Users/me/Documents/"))
        try await Task.sleep(for: .milliseconds(100))
        #expect(slice?.label == "LOCK · UNLOCK" && reader.reads == 0)
        controller.hide()
    }
}
