import CoreGraphics
import Foundation
import PDFKit
import Synchronization
import Testing
import ZivletCore
import ZivletEngineKit

@testable import EngineVision

/// Copy Text and Read QR draw untrusted pages, so each page's steps run under the worker's watchdog; the Vision request
/// between them does not. Time is injected: a step that "takes too long" fires the timers itself.
@Suite("A PDF page that hangs stops the worker, a slow recognition does not", .timeLimit(.minutes(1)))
struct PageWatchdogTests {
    /// The timers that are armed now, and how often one of them fired.
    final class Timers: Sendable {
        private let armed = Mutex<[Int: @Sendable () -> Void]>([:])
        private let next = Mutex(0)
        let stuck = Mutex(0)

        var watchdog: PDFWatchdog {
            PDFWatchdog(
                schedule: { _, fire in
                    let id = self.next.withLock { count in
                        count += 1
                        return count
                    }
                    self.armed.withLock { $0[id] = fire }
                    return { self.armed.withLock { $0[id] = nil } }
                }, poll: { _, _ in {} }, onStuck: { self.stuck.withLock { $0 += 1 } })
        }

        func passEveryBudget() { armed.withLock { Array($0.values) }.forEach { $0() } }
    }

    /// A page whose text, or whose drawing, outlives every budget.
    final class SlowPage: PDFPage {
        var timers: Timers?
        var isSlowToRead = false

        override var string: String? {
            if isSlowToRead { timers?.passEveryBudget() }
            return ""
        }

        override func bounds(for box: PDFDisplayBox) -> CGRect {
            if !isSlowToRead { timers?.passEveryBudget() }
            return CGRect(x: 0, y: 0, width: 72, height: 72)
        }
    }

    /// Outlives every budget too, and lets another PDF step have its turn meanwhile.
    struct SlowRecognizer: TextRecognizing, BarcodeDetecting {
        let timers: Timers

        func recognize(_ image: CGImage, languages: [LanguageTag]) async throws(TextError) -> RecognizedPage {
            let turn = timers.watchdog.guarding(inputBytes: 0) { "had its turn" }
            timers.passEveryBudget()
            return RecognizedPage(text: turn)
        }

        func detect(_ image: CGImage) async throws -> [DetectedCode] {
            _ = timers.watchdog.guarding(inputBytes: 0) { 0 }
            timers.passEveryBudget()
            return []
        }
    }

    private func page(_ timers: Timers?, slowToRead: Bool = false) throws -> SlowPage {
        let image = NSImage(size: NSSize(width: 72, height: 72), flipped: false) { _ in true }
        let page = try #require(SlowPage(image: image))
        page.timers = timers
        page.isSlowToRead = slowToRead
        return page
    }

    @Test(arguments: [true, false])
    func aCopyTextPageHasABudget(slowToRead: Bool) async throws {
        let timers = Timers()
        let page = try page(timers, slowToRead: slowToRead)
        _ = try await PDFTextSource.read(
            page, of: 0, recognizer: SlowRecognizer(timers: Timers()), languages: [.english],
            watchdog: timers.watchdog)
        #expect(timers.stuck.withLock { $0 } > 0)
    }

    @Test func aReadQRPageHasABudget() async throws {
        let timers = Timers()
        let reader = CodeReader(detector: SlowRecognizer(timers: Timers()), watchdog: timers.watchdog)
        _ = try await reader.codes(on: try page(timers), of: 0)
        #expect(timers.stuck.withLock { $0 } > 0)
    }

    @Test func aSlowRecognitionHasNoBudgetAndHoldsNoTurn() async throws {
        let timers = Timers()
        let recognizer = SlowRecognizer(timers: timers)
        let read = try await PDFTextSource.read(
            try page(nil), of: 0, recognizer: recognizer, languages: [.english], watchdog: timers.watchdog)
        _ = try await CodeReader(detector: recognizer, watchdog: timers.watchdog).codes(on: try page(nil), of: 0)
        #expect(read.text == "had its turn")
        #expect(timers.stuck.withLock { $0 } == 0)
    }
}
