import EngineOfficeCrypto
import Foundation
import OfficeTestSupport
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

/// The time and memory budgets for Office files, judged by `make timing` below the load limit.
/// The budget names an idle M1 and the lines name this Mac, so a pass here is not a pass there. Each time covers all
/// the engine does for a job: the look at the file, the private copy, the 100,000 rounds, the work and the check of the
/// result. The engine runs as a debug build here.
@Suite("Office lock wall time and memory", .enabled(if: TimingGate.isEnabled()), .serialized)
struct OfficeCryptoTiming {
    static let jobBudget = Duration.seconds(2)
    static let probeBudget = Duration.milliseconds(30)
    static let probeSamples = 20
    static let cancelAfter = Duration.milliseconds(200)
    static let cancelBudget = Duration.seconds(1)
    static let footprintBudget = 32_000_000
    static let machine = "on this Mac, not an idle M1"
    /// Just under the largest package the engine takes.
    private static let largestPackage = 127_900_000

    private let rig: TimingRig
    private let clock = ContinuousClock()

    init() throws { rig = try TimingRig() }

    @Test func a38MBFileIsLockedAndUnlockedWithinItsBudget() async throws {
        let secret = JobSecret(utf8: "zv-timing-" + UUID().uuidString)
        let plain = rig.dir.url.appending(path: "Large.docx")
        try OOXMLFixtures.docx.package(.large).write(to: plain)
        var locked = plain
        let locking = try await clock.measure {
            locked = try await rig.run(.lock(nil), plain, JobSecrets(newUser: secret))
        }
        let unlocking = try await clock.measure { _ = try await rig.run(.unlock, locked, JobSecrets(input: secret)) }

        for (label, elapsed) in [("lock", locking), ("unlock", unlocking)] {
            TimingGate.report("office \(label) 38 MB \(TimingGate.milliseconds(elapsed)) of 2000 ms, \(Self.machine)")
            #expect(elapsed <= Self.jobBudget)
        }
    }

    @Test func theLargestFileIsRecognisedWithinItsBudget() async throws {
        let secret = JobSecret(utf8: "zv-timing-" + UUID().uuidString)
        let locked = try await rig.run(
            .lock(nil), rig.package(bytes: Self.largestPackage), JobSecrets(newUser: secret))
        let reader = OfficeProbeReader()

        var samples: [Duration] = []
        for _ in 0..<Self.probeSamples {
            let start = clock.now
            let answer = await reader.inspect(locked)
            samples.append(start.duration(to: clock.now))
            #expect(throws: Never.self) { try answer.get() }
        }

        let p95 = try Durations(samples).percentile(95)
        TimingGate.report("office probe 128 MB p95 \(TimingGate.milliseconds(p95)) of 30 ms, \(Self.machine)")
        #expect(p95 <= Self.probeBudget)
    }

    @Test func aCancelledLockStopsWithinItsBudget() async throws {
        let plain = try rig.package(bytes: Self.largestPackage)
        let rig = rig
        let lock = Task {
            try await rig.run(.lock(nil), plain, JobSecrets(newUser: JobSecret(utf8: "zv-" + UUID().uuidString)))
        }
        try await Task.sleep(for: Self.cancelAfter)
        let cancelled = clock.now
        lock.cancel()
        let result = await lock.result
        let elapsed = cancelled.duration(to: clock.now)

        TimingGate.report("office cancel of a 128 MB lock \(TimingGate.milliseconds(elapsed)) of 1000 ms")
        #expect(throws: JobError.cancelled, "the lock must still be running when it is cancelled") { try result.get() }
        #expect(elapsed <= Self.cancelBudget)
    }

    @Test func theLargestLockStaysWithinItsMemoryBudget() async throws {
        let plain = try rig.package(bytes: Self.largestPackage)
        let secrets = JobSecrets(newUser: JobSecret(utf8: "zv-" + UUID().uuidString))
        let before = try Footprint.now()
        let sampler = Footprint.sampler()

        _ = try await rig.run(.lock(nil), plain, secrets)

        sampler.cancel()
        let peak = try await sampler.value
        let grown = max(0, peak - before)
        TimingGate.report("office lock 128 MB footprint +\(grown / 1_000_000) MB of 32 MB")
        #expect(grown <= Self.footprintBudget)
    }
}

/// Runs the engine as the worker does, each job in a staging folder of its own.
private struct TimingRig: Sendable {
    let dir: TempDir

    init() throws { dir = try TempDir(prefix: "zivlet-office-timing") }

    /// The staged result.
    func run(_ mode: ProtectSpec.Mode, _ source: URL, _ secrets: JobSecrets) async throws -> URL {
        let (engine, job) = (OfficeEngine(), JobID())
        let staged = try dir.folder(".zivlet-\(job)").appending(path: "staged.docx")
        try Data().write(to: staged)
        let request = try JobRequest(
            id: job, input: InputItem(url: source, format: .docx, byteCount: 1),
            operation: .protect(ProtectSpec(mode: mode)), destination: dir.url)
        let plan = try await engine.prepare(request, workspace: JobWorkspace(job: job, stagedFile: staged))
        let output = try await engine.execute(plan, context: ExecutionContext(), secrets: secrets)
        try await engine.verify(output, plan: plan, secrets: secrets)
        return staged
    }

    /// A file that starts as a package does, written in pieces so that it never lies in this process's memory.
    func package(bytes: Int) throws -> URL {
        let url = dir.url.appending(path: "Largest.docx")
        let piece = OOXMLFixtures.docx.package(.small)
        try Data().write(to: url)
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        var left = bytes
        while left > 0 {
            try file.write(contentsOf: piece.prefix(left))
            left -= min(left, piece.count)
        }
        return url
    }
}

/// The memory this process answers for; clean mapped pages are not in it.
private enum Footprint {
    private static let interval = Duration.milliseconds(50)

    struct Unreadable: Error { let code: kern_return_t }

    static func now() throws -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let code = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard code == KERN_SUCCESS else { throw Unreadable(code: code) }
        return Int(info.phys_footprint)
    }

    /// Looks every 50 ms until it is cancelled, and then gives the most it saw.
    static func sampler() -> Task<Int, any Error> {
        Task.detached {
            var peak = try now()
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                peak = max(peak, try now())
            }
            return peak
        }
    }
}
