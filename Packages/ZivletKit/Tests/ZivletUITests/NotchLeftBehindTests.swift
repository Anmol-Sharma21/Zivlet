import Foundation
import Testing
import ZivletCore
import ZivletNotchCore
import ZivletRuntime

@testable import ZivletUI

/// A hidden folder that could not be removed holds the user's files, so the island keeps saying so until it is closed.
@Suite("Working files left behind, on the island")
struct NotchLeftBehindTests {
    private let folder = URL(fileURLWithPath: "/Volumes/Stick/.zivlet-1234", isDirectory: true)
    private let start = Duration.seconds(1)

    private func leaving(_ snapshot: BatchSnapshot) throws -> BatchSnapshot {
        snapshot.applying(.leftBehind(snapshot.batch, try #require(snapshot.items[0].job), folder))
    }

    private func batches() throws -> [BatchSnapshot] {
        [
            try HUDFx.cancelled(), try HUDFx.failed(error: .diskFull),
            try HUDFx.finished(outputs: [("a.png", before: 2, after: 1)]),
        ]
    }

    @Test func itWaitsInTheTabUntilClosed() throws {
        for batch in try batches() {
            let board = NotchHUDBoard().updating(try leaving(batch), display: 1, now: start)
            #expect(board.toastGlyph(on: 1) == .failed)
            let later = board.expiring(now: start + .seconds(600))
            #expect(later.request(on: 1)?.resting == .collapsed && later.tab(on: 1)?.failed == true)
            #expect(ResultCardModel(try leaving(batch)).notes.contains { $0.contains(folder.path) })
        }
    }

    /// A cancelled job finds out after its batch has ended, while the toast is up or when it has gone.
    @Test func itIsToldAfterTheEndToo() throws {
        let batch = try HUDFx.cancelled()
        #expect(NotchHUDBoard.key(batch) != NotchHUDBoard.key(try leaving(batch)))
        for wait in [Duration.seconds(1), .seconds(60)] {
            let told = NotchHUDBoard().updating(batch, display: 1, now: start).expiring(now: start + wait)
                .updating(try leaving(batch), display: 1, now: start + wait)
            #expect(told.request(on: 1)?.resting == .toast)
            #expect(told.expiring(now: start + wait + .seconds(600)).tab(on: 1)?.failed == true)
            #expect(told.announcements.last?.text == "A hidden folder couldn't be removed.")
        }
    }

    @Test func theToastSaysIt() throws {
        let board = NotchHUDBoard().updating(try leaving(HUDFx.cancelled()), display: 1, now: start)
        #expect(board.toastLine(on: 1) == "A hidden folder couldn't be removed · .zivlet-1234")
    }
}
