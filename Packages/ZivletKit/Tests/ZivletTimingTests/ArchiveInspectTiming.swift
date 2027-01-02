import ArchiveTestSupport
import EngineArchive
import Foundation
import TestSupport
import Testing
import ZivletEngineKit

/// The budget: whether a ZIP of 1,800 files is locked is known within 50 ms, judged by `make timing` below the
/// load limit.
@Suite("ZIP inspection wall time", .enabled(if: TimingGate.isEnabled()), .serialized)
struct ArchiveInspectTiming {
    static let budgetMilliseconds = 50
    static let samples = 20
    static let fileCount = 1_800

    @Test func aLargeZipIsInspectedWithinTheBudget() async throws {
        let dir = try TempDir()
        let entries = (0..<Self.fileCount).map { TestEntry.file("folder \($0 % 40)/file \($0).txt", "contents \($0)") }
        let zip = try ArchiveWriter.write(.zipAES(password: "pw"), entries, to: dir.url.appending(path: "a.zip"))
        let inspector = ArchiveInspector()
        var samples: [Duration] = []
        for _ in 0..<Self.samples {
            let start = ContinuousClock.now
            let answer = await inspector.inspect(zip)
            samples.append(ContinuousClock.now - start)
            let count = Self.fileCount
            #expect(
                answer
                    == .read(ArchiveFacts(entryCount: count, filledCount: count, encryptedCount: count, weakCount: 0)))
        }
        let p95 = try Durations(samples).percentile(95)
        TimingGate.report("ZIP inspection p95 \(TimingGate.milliseconds(p95)) of \(Self.budgetMilliseconds) ms")
        #expect(p95 <= .milliseconds(Self.budgetMilliseconds))
    }
}
