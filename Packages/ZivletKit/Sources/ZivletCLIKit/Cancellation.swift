import Synchronization

/// Ctrl-C, told to whatever runs. Each action runs once, and at once when the cancel came first.
public final class Cancellation: Sendable {
    private struct State {
        var isCancelled = false
        var actions: [@Sendable () -> Void] = []
    }

    private let state = Mutex(State())

    public init() {}

    public var isCancelled: Bool { state.withLock(\.isCancelled) }

    public func cancel() {
        let actions = state.withLock { state in
            defer { state = State(isCancelled: true, actions: []) }
            return state.actions
        }
        for action in actions { action() }
    }

    func onCancel(_ action: @escaping @Sendable () -> Void) {
        let runsNow = state.withLock { state in
            if !state.isCancelled { state.actions.append(action) }
            return state.isCancelled
        }
        if runsNow { action() }
    }
}
