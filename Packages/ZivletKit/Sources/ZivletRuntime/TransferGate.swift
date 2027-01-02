import Foundation
import Synchronization

/// The Moves, Copies to… and their Undos that run now, so that quitting waits for them. From `close` on none starts, and
/// one that copies stops there and removes what it has of that item.
public final class TransferGate: Sendable {
    public static let shared = TransferGate()

    private struct State {
        var running = 0
        var isClosed = false
    }

    private static let pause = Duration.milliseconds(50)
    private let state = Mutex(State())

    public init() {}

    public var isClosed: Bool { state.withLock(\.isClosed) }

    /// False once closed; otherwise `leave` must follow.
    public func enter() -> Bool {
        state.withLock { state in
            guard !state.isClosed else { return false }
            state.running += 1
            return true
        }
    }

    public func leave() { state.withLock { $0.running -= 1 } }

    /// Whether all had ended within `limit`. What is left then is removed at the next launch (`HiddenCopyRecords`).
    public func close(within limit: Duration) async -> Bool {
        state.withLock { $0.isClosed = true }
        let deadline = ContinuousClock.now + limit
        while state.withLock({ $0.running > 0 }) {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: Self.pause)
        }
        return true
    }
}
