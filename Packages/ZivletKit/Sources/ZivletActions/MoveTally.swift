import Foundation
import ZivletRuntime

/// What a running Move has done so far, in the order of its items. Those copied to another drive wait in a group
/// (`PlacedCopy`) until their originals go to the Trash.
nonisolated struct MoveTally {
    enum Step {
        case done(MovedItem)
        case placed(PlacedCopy, SavedModes?)
    }

    let flush: HiddenCopy.Flush
    let trash: MoveExecutor.Trash
    private(set) var moved: [MovedItem] = []
    private var failures: [MoveFailure] = []
    private var group: [(copy: PlacedCopy, modes: SavedModes?)] = []

    init(flush: @escaping HiddenCopy.Flush, trash: @escaping MoveExecutor.Trash) {
        self.flush = flush
        self.trash = trash
    }

    mutating func add(_ result: Result<Step, MoveFailure.Reason>, of source: URL) {
        if case .success(.placed(let copy, let modes)) = result {
            group.append((copy, modes))
            if PlacedCopy.isEnough(group.map(\.copy)) { finishGroup() }
            return
        }
        finishGroup()
        switch result {
        case .success(.done(let item)): moved.append(item)
        case .success(.placed): break
        case .failure(let reason): failures.append(MoveFailure(url: source, reason: reason))
        }
    }

    mutating func report(_ plan: MovePlan, cancelled: [URL] = []) -> MoveReport {
        finishGroup()
        return MoveReport(moved: moved, failures: failures, skipped: plan.skipped, cancelled: cancelled)
    }

    mutating func finishGroup() {
        for (item, outcome) in zip(group, PlacedCopy.finish(group.map(\.copy), flush: flush, trash: trash)) {
            let (source, target) = (item.copy.original, item.copy.place)
            if let reason = Self.reason(outcome) {
                failures.append(MoveFailure(url: source, reason: reason))
            } else {
                moved.append(
                    MovedItem(source: source, target: target, stamp: FileStamp.read(target), modes: item.modes))
            }
        }
        group = []
    }

    private static func reason(_ outcome: PlacedCopy.Outcome) -> MoveFailure.Reason? {
        switch outcome {
        case .trashed: nil
        case .notSaved: .notSaved
        case .changed: .changedMeanwhile
        case .unreadable(let code): .originalUnreadable(errno: code)
        case .copyGone: .copyGone
        case .trashRefused: .originalKept
        }
    }
}
