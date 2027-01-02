import Foundation
import TestSupport
import Testing
import ZivletCore
import ZivletTrigger

/// The budget: the hints for a drag are read within 30 ms, judged by `make timing` below the load limit.
/// The most files a drag may have, each larger than what is read of it.
@Suite("LOCK · UNLOCK label probe wall time", .enabled(if: TimingGate.isEnabled()), .serialized)
struct ProtectLabelTiming {
    static let budgetMilliseconds = 30
    static let samples = 20
    static let fileSize = 1_000_000

    @Test func theMostFilesAreReadWithinTheBudget() throws {
        let dir = try TempDir()
        let real = try #require(realpath(dir.url.path, nil))
        defer { free(real) }
        let home = URL(fileURLWithPath: String(cString: real), isDirectory: true)
        let trailer = Data("\nxref\ntrailer\n<</Size 8/Encrypt 5 0 R>>\nstartxref\n\(Self.fileSize + 1)\n%%EOF\n".utf8)
        let files = try (0..<ProtectLabelProbe.maxItems).map { index in
            let url = home.appending(path: "\(index).pdf")
            try (Data(repeating: 0x78, count: Self.fileSize) + trailer).write(to: url)
            return url
        }
        let reader = SystemProbeReader(home: home)
        let window = try #require(EncryptionHint.window(for: .pdf))

        let samples = try (0..<Self.samples).map { _ in
            try ContinuousClock().measure {
                for file in files {
                    let facts = try #require(reader.facts(of: file))
                    #expect(PreDropProbePolicy.allows(facts))
                    let bytes = try #require(reader.read(file, head: window.head, tail: window.tail))
                    let hint = EncryptionHint.read(.pdf, head: bytes.head, tail: bytes.tail, size: bytes.size)
                    #expect(hint == .encrypted)
                }
            }
        }

        let p95 = try Durations(samples).percentile(95)
        TimingGate.report("label probe p95 \(TimingGate.milliseconds(p95)) of \(Self.budgetMilliseconds) ms")
        #expect(p95 <= .milliseconds(Self.budgetMilliseconds))
    }
}
