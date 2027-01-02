import CoreGraphics
import Foundation
import Synchronization
import Testing
import ZivletCore

@testable import EngineVision

@Suite("Warm-up state: once per OS build and language set, never looping within a launch")
struct WarmupStateTests {
    let hindi = TextWarmupRecord(osBuild: "26A1", languages: ["hi-Deva", "en-Latn"])

    @Test func aFreshInstallNeedsAWarmUp() {
        let state = WarmupState.initial(stored: nil, current: hindi)
        #expect(state.phase == .needed && state.shouldStart)
    }

    @Test func doneForTheSameBuildAndLanguagesNeedsNothing() {
        let state = WarmupState.initial(stored: hindi, current: hindi)
        #expect(state.phase == .done && !state.shouldStart)
    }

    @Test func anotherOSBuildNeedsItAgain() {
        let updated = TextWarmupRecord(osBuild: "26B5", languages: hindi.languages)
        #expect(WarmupState.initial(stored: hindi, current: updated).phase == .needed)
    }

    /// The worker's container is where macOS keeps the prepared model. A record from before there was one names none.
    @Test func anotherPlaceOfTheModelNeedsItAgain() {
        let (here, there) = (UUID(), UUID())
        let current = TextWarmupRecord(osBuild: "26A1", languages: hindi.languages, modelStore: here)
        for stored in [hindi, TextWarmupRecord(osBuild: "26A1", languages: hindi.languages, modelStore: there)] {
            #expect(WarmupState.initial(stored: stored, current: current).shouldStart)
        }
        #expect(WarmupState.initial(stored: current, current: current).phase == .done)
    }

    @Test func aRecordIsMadeOfWhatTheWorkerSays() {
        let store = UUID()
        let capabilities = VisionCapabilities(languages: [.english], osBuild: "26A1", modelStore: store)
        #expect(
            TextWarmupRecord(capabilities, languages: [.hindi, .english])
                == TextWarmupRecord(osBuild: "26A1", languages: ["hi-Deva", "en-Latn"], modelStore: store))
    }

    @Test func anotherLanguageSetNeedsItAgain() {
        let english = TextWarmupRecord(osBuild: "26A1", languages: ["en-Latn"])
        let state = WarmupState.initial(stored: hindi, current: hindi).changed(to: english)
        #expect(state.phase == .needed && state.shouldStart)
    }

    @Test func runningThenFinishedIsDoneWithTheRecordToStore() {
        let state = WarmupState.initial(stored: nil, current: hindi).started()
        #expect(state.phase == .running && !state.shouldStart)
        let done = state.finished()
        #expect(done.phase == .done && done.record == hindi)
    }

    @Test func anInterruptedWarmUpStaysNeededButIsNotRetriedThisLaunch() {
        let state = WarmupState.initial(stored: nil, current: hindi).started().interrupted()
        #expect(state.phase == .needed && !state.shouldStart)
        #expect(WarmupState.initial(stored: nil, current: hindi).shouldStart, "the next launch tries again")
    }

    @Test func aLanguageChangeAfterAnInterruptionMayTryOnce() {
        let english = TextWarmupRecord(osBuild: "26A1", languages: ["en-Latn"])
        let state = WarmupState.initial(stored: nil, current: hindi).started().interrupted().changed(to: english)
        #expect(state.shouldStart)
    }

    @Test func theSameRecordChangesNothing() {
        let state = WarmupState.initial(stored: hindi, current: hindi)
        #expect(state.changed(to: hindi) == state)
    }

    @Test func theRecordNamesTheLanguagesInOrder() {
        let record = TextWarmupRecord(osBuild: "x", languages: [LanguageTag.hindi, .english])
        #expect(record.languages == ["hi-Deva", "en-Latn"])
    }
}

@Suite("Vision warm-up: three sizes in the production configuration")
struct VisionWarmupTests {
    @Test func threeImagesAreRecognisedWithTheLanguages() async throws {
        let recognizer = RecordingRecognizer()
        try await VisionWarmup.run(recognizer: recognizer, languages: [.hindi, .english])
        #expect(
            recognizer.sizes.withLock { $0 } == [
                CGSize(width: 64, height: 64), CGSize(width: 1024, height: 1024), CGSize(width: 2550, height: 3300),
            ])
    }

    @Test func aCancelledWarmUpStops() async throws {
        let recognizer = RecordingRecognizer()
        let task = Task {
            try? await Task.sleep(for: .seconds(5))
            try await VisionWarmup.run(recognizer: recognizer, languages: [.english])
        }
        task.cancel()
        await #expect(throws: TextError.cancelled) { try await task.value }
        #expect(recognizer.calls == 0)
    }

    @Test func theImagesCarryTextInEachScript() throws {
        let images = try VisionWarmup.images(languages: [.hindi, .english])
        #expect(images.count == 3)
        #expect(VisionWarmup.lines(for: [.hindi, .english]).count == 2)
        #expect(VisionWarmup.lines(for: [.english]).count == 1)
    }
}
