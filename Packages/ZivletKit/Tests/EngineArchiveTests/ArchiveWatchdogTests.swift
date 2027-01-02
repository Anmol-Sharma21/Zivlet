import Foundation
import Synchronization
import Testing
import ZivletCore

@testable import EngineArchive

@Suite struct ArchiveWatchdogTests {
    /// Runs one step that the poll looks at once, and counts how often the worker would have been stopped.
    private func stops(footprint: Int64?, ceiling: Int64) -> Int {
        let count = Mutex(0)
        let ended = Mutex(false)
        let watchdog = ArchiveWatchdog(
            poll: { tick in
                tick()
                return { ended.withLock { $0 = true } }
            }, footprint: { footprint }, memoryCeiling: ceiling, onStuck: { count.withLock { $0 += 1 } })
        #expect(watchdog.guarding { 7 } == 7)
        #expect(ended.withLock { $0 })
        return count.withLock { $0 }
    }

    @Test func onlyAFootprintPastTheCeilingStopsTheWorker() {
        #expect(stops(footprint: 11, ceiling: 10) == 1)
        #expect(stops(footprint: 10, ceiling: 10) == 0)
        #expect(stops(footprint: nil, ceiling: 10) == 0)
    }

    @Test func itStopsLookingWhenTheStepFails() {
        let ended = Mutex(false)
        let watchdog = ArchiveWatchdog(poll: { _ in { ended.withLock { $0 = true } } }, onStuck: {})
        #expect(throws: JobError.cancelled) { try watchdog.guarding { () throws(JobError) in throw .cancelled } }
        #expect(ended.withLock { $0 })
    }

    @Test func theRealFootprintIsRead() throws {
        #expect(try #require(ArchiveWatchdog.processFootprint()) > 1_000_000)
    }
}
