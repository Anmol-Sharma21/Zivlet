import EngineTestSupport
import Foundation
import Synchronization
import Testing
import ZivletCore

@testable import ZivletEngineKit

@Suite("SharedLoad: one load for concurrent callers, failures retried")
struct SharedLoadTests {
    @Test func concurrentCallersShareOneLoadAndLaterCallersReuseIt() async throws {
        let loads = Mutex(0)
        let shared = SharedLoad<Int>()
        let load: @Sendable () async throws(JobError) -> Int = {
            loads.withLock { $0 += 1 }
            try? await Task.sleep(for: .milliseconds(20))
            return 7
        }
        let values = try await withThrowingTaskGroup(of: Int.self) { group in
            for _ in 0..<10 { group.addTask { try await shared.value(load) } }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        #expect(values == Array(repeating: 7, count: 10))
        #expect(try await shared.value(load) == 7)
        #expect(loads.withLock { $0 } == 1)
    }

    /// The load ends only when the test says so, or after a time no busy machine needs: a waiter that waited for it
    /// would see that it has ended.
    @Test func aCancelledWaiterStopsWaitingAndTheLoadStillCompletesForOthers() async throws {
        let (begun, end) = (Signal(), Signal())
        let shared = SharedLoad<Int>()
        let load: @Sendable () async throws(JobError) -> Int = {
            begun.fire()
            await end.wait()
            return 7
        }
        let other = Task { try await shared.value(load) }
        await begun.wait()
        let waiter = Task { try await shared.value(load) }
        let latest = Task {
            try await Task.sleep(for: .seconds(20))
            end.fire()
        }
        defer { latest.cancel() }
        try await Task.sleep(for: .milliseconds(50))
        waiter.cancel()
        await #expect(throws: JobError.cancelled) { try await waiter.value }
        #expect(!end.hasFired)
        end.fire()
        #expect(try await other.value == 7)
    }

    @Test func anAlreadyCancelledCallerDoesNotStartALoad() async {
        let loads = Mutex(0)
        let shared = SharedLoad<Int>()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await shared.value { () async throws(JobError) in
                loads.withLock { $0 += 1 }
                return 1
            }
        }
        await #expect(throws: JobError.cancelled) { try await task.value }
        #expect(loads.withLock { $0 } == 0)
    }

    @Test func aFailureReachesEveryWaiterAndIsNotKept() async throws {
        let attempts = Mutex(0)
        let shared = SharedLoad<Int>()
        let load: @Sendable () async throws(JobError) -> Int = {
            let attempt = attempts.withLock { count in
                count += 1
                return count
            }
            try? await Task.sleep(for: .milliseconds(10))
            if attempt == 1 { throw .engineMissing(.media) }
            return attempt
        }
        await #expect(throws: JobError.engineMissing(.media)) { try await shared.value(load) }
        #expect(try await shared.value(load) == 2)
        #expect(try await shared.value(load) == 2)
    }
}
