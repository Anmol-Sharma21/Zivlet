import Darwin
import Foundation
import ZivletRuntime

/// Runs a `MovePlan`. Same volume: `ExclusiveRename`, stepping to the next free name
/// when something appeared at the target since planning. Another volume: copy into a hidden
/// `.zivlet-move-<id>` in the destination, check size and item count, rename into place exclusively, and trash
/// the original once the copy is surely saved and if nobody changed it meanwhile. A failed check removes the copy and
/// leaves the original alone. Copy to… runs the same copy, check
/// and rename on every volume and never trashes the original. Each item is independent.
nonisolated public struct MoveExecutor: Sendable {
    public typealias Copy = @Sendable (_ source: URL, _ copy: URL) throws(MoveIOError) -> Void
    public typealias Trash = @Sendable (URL) throws -> Void
    /// Items done so far and the plan's step count; called on the executor's thread after each step.
    public typealias Progress = @Sendable (_ done: Int, _ total: Int) -> Void
    /// Renames without replacing anything: nil when it worked, else `errno` (`EEXIST` when the name is taken).
    public typealias Rename = @Sendable (_ source: URL, _ target: URL) -> Int32?
    /// Hears all that is done so far, in the midst of the run and at its end.
    public typealias Record = @Sendable ([MovedItem]) async -> Void
    static let hiddenPrefix = HiddenCopy.prefix
    /// Every `Record` tells all of it, so very many quick items are not each told.
    private static let recordPause = Duration.milliseconds(250)

    private let copy: Copy
    private let rename: Rename
    private let trash: Trash
    private let flush: HiddenCopy.Flush
    private let records: HiddenCopyRecords
    private let gate: TransferGate

    public init(
        copy: Copy? = nil, rename: @escaping Rename = MoveExecutor.renameExclusive,
        trash: @escaping Trash = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) },
        flush: @escaping HiddenCopy.Flush = HiddenCopy.flush, records: HiddenCopyRecords = HiddenCopyRecords(),
        gate: TransferGate = .shared
    ) {
        self.copy = copy ?? Self.copyTree(until: gate)
        self.rename = rename
        self.trash = trash
        self.flush = flush
        self.records = records
        self.gate = gate
    }

    /// Runs every step in order and reports `progress(done, total)` after each. Cancellation is checked before each
    /// step, never inside one: an item that has started (a cross-volume copy included) finishes, so no half copy is
    /// left, and the steps not started are listed in the report's `cancelled`. Quitting (`TransferGate`) does stop a copy,
    /// which is then removed and listed there too.
    @concurrent public func run(
        _ plan: MovePlan, progress: Progress = { _, _ in }, record: Record = { _ in }
    ) async -> MoveReport {
        guard gate.enter() else {
            return MoveReport(moved: [], failures: [], skipped: plan.skipped, cancelled: plan.steps.map(\.source))
        }
        defer { gate.leave() }
        let report = await perform(plan, progress, record)
        if !report.moved.isEmpty { await record(report.moved) }
        return report
    }

    private func perform(_ plan: MovePlan, _ progress: Progress, _ record: Record) async -> MoveReport {
        var recorded = ContinuousClock.now - Self.recordPause
        var tally = MoveTally(flush: flush, trash: trash)
        for (index, step) in plan.steps.enumerated() {
            let rest = plan.steps[index...].map(\.source)
            guard !Task.isCancelled, !gate.isClosed else { return tally.report(plan, cancelled: rest) }
            let result = perform(step, in: plan.destination, &tally)
            if case .failure(.copyFailed(errno: ECANCELED)) = result, gate.isClosed {
                return tally.report(plan, cancelled: rest)
            }
            tally.add(result, of: step.source)
            if tally.moved.count > 0, ContinuousClock.now - recorded >= Self.recordPause {
                await record(tally.moved)
                recorded = .now
            }
            progress(index + 1, plan.steps.count)
        }
        return tally.report(plan)
    }

    private func perform(_ step: MoveStep, in folder: URL, _ tally: inout MoveTally) -> Result<
        MoveTally.Step, MoveFailure.Reason
    > {
        guard step.kind == .copy || !HiddenCopy.isLocked(step.source) else { return .failure(.locked) }
        return switch step.kind {
        case .rename: renameInPlace(step).map(MoveTally.Step.done)
        case .copyThenTrash: copyBeforeTrash(step, in: folder, &tally)
        case .copy:
            copyAndPlace(step, in: folder).map {
                .done(MovedItem(source: step.source, target: $0, stamp: FileStamp.readOutput($0)))
            }
        }
    }

    private func renameInPlace(_ step: MoveStep) -> Result<MovedItem, MoveFailure.Reason> {
        claim(step) { rename(step.source, $0) }.mapError(Self.reason).map {
            MovedItem(source: step.source, target: $0, stamp: FileStamp.read($0))
        }
    }

    private func copyBeforeTrash(_ step: MoveStep, in folder: URL, _ tally: inout MoveTally) -> Result<
        MoveTally.Step, MoveFailure.Reason
    > {
        let stamp: FileStamp
        do {
            stamp = try HiddenCopy.stamp(step.source)
        } catch {
            return .failure(error.code == ENOENT ? .copyFailed(errno: ENOENT) : .unreadable(errno: error.code))
        }
        if PlacedCopy.isLarge(stamp) { tally.finishGroup() }
        let modes = SavedModes.areNeeded(in: folder) ? SavedModes.read(step.source) : nil
        return copyAndPlace(step, in: folder).map {
            .placed(PlacedCopy(original: step.source, place: $0, stamp: stamp), modes)
        }
    }

    /// Copies under a hidden name in the destination, checks size and item count, then claims the name exclusively.
    private func copyAndPlace(_ step: MoveStep, in folder: URL) -> Result<URL, MoveFailure.Reason> {
        let hidden = HiddenCopy.newPlace(in: folder)
        records.add(hidden)
        do {
            try copy(step.source, hidden)
        } catch {
            let reason = error.fork.map(MoveFailure.Reason.resourceFork) ?? .copyFailed(errno: error.code)
            return .failure(removing(hidden, after: reason))
        }
        if let code = HiddenCopy.settle(hidden, like: step.source) {
            return .failure(removing(hidden, after: .copyFailed(errno: code)))
        }
        guard let original = TreeSummary.read(step.source), original == TreeSummary.read(hidden) else {
            return .failure(removing(hidden, after: .verifyFailed))
        }
        let placed = claim(step) { target in HiddenCopy.unlocked(hidden) { rename(hidden, target) } }
        if case .success = placed { records.remove(hidden) }
        return placed.mapError { removing(hidden, after: Self.reason($0)) }
    }

    /// Tries the planned target, then `name 2`, `name 3`, … while the kernel answers `EEXIST`.
    private func claim(_ step: MoveStep, _ attempt: (URL) -> Int32?) -> Result<URL, MoveIOError> {
        let folder = step.target.deletingLastPathComponent()
        let name = step.source.lastPathComponent
        for counter in [nil] + (2...MoveNames.maxCandidates).map(Optional.some) {
            let planned =
                counter.map {
                    folder.appending(
                        path: MoveNames.candidate(name, counter: $0, kind: step.itemKind), directoryHint: .notDirectory)
                } ?? step.target
            let target = HiddenCopy.place(planned)
            guard let code = attempt(target) else { return .success(target) }
            guard code == EEXIST else { return .failure(MoveIOError(code: code)) }
        }
        return .failure(MoveIOError(code: EEXIST))
    }

    private static func reason(_ error: MoveIOError) -> MoveFailure.Reason {
        error.code == EEXIST ? .noFreeName : .moveFailed(errno: error.code)
    }

    /// Why the item was not copied, once its hidden copy is removed.
    private func removing(_ hidden: URL, after reason: MoveFailure.Reason) -> MoveFailure.Reason {
        records.discard(hidden) ? reason : .copyLeft(hidden, after: reason)
    }

    /// Nothing at the target is ever replaced.
    public static let renameExclusive: Rename = { source, target in ExclusiveRename.rename(source, to: target) }

    /// With metadata and everything in it, never over anything.
    public static let copyTree: Copy = copyTree(until: .shared)

    private static func copyTree(until gate: TransferGate) -> Copy {
        { source, copy throws(MoveIOError) in
            if let failure = HiddenCopy.make(copy, of: source, isStopped: { gate.isClosed }) {
                throw MoveIOError(code: failure.code, fork: failure.fork)
            }
        }
    }
}
