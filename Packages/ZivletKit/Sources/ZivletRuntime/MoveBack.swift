import Darwin
import Foundation
import ZivletCore

/// Puts a moved item back in its old place for Undo, never over anything: with a rename, or from another volume as the
/// move itself went (`MoveExecutor`), with a hidden copy that is compared and only then renamed into place. The moved
/// item then goes to the Trash, once the other is surely saved and unless someone changed it meanwhile. Nothing is ever
/// removed for good.
struct MoveBack: Sendable {
    enum Failure: Error, Equatable {
        /// The item is where it was.
        case notMoved(errno: Int32)
        /// The copy was gone before the moved item could go to the Trash; that is where it was.
        case copyGone
        /// It is back, and the other one is still there too.
        case copyLeft
        /// It is back, and the other one was changed while it was copied.
        case changed
        /// Zivlet is quitting; the item is where it was.
        case stopped
        /// The item is where it was.
        case locked
        /// Something in it cannot be read; the item is where it was.
        case unreadable(errno: Int32)
    }

    let trash: @Sendable (URL) throws -> Void
    var flush: HiddenCopy.Flush = HiddenCopy.flush
    var records = HiddenCopyRecords()
    var gate = TransferGate.shared

    func move(_ moved: URL, to original: URL, modes: SavedModes? = nil) throws(Failure) {
        guard let copy = try place(moved, at: original, modes) else { return }
        if let failure = finish([copy]).first ?? nil { throw failure }
    }

    /// Several, with the copies from other drives finished in groups (`PlacedCopy`).
    func move(_ moves: [UndoMove]) -> (restored: [URL], skipped: [UndoSkip]) {
        var restored: [URL] = []
        var skipped: [UndoSkip] = []
        var group: [(move: UndoMove, copy: PlacedCopy)] = []
        func finishGroup() {
            for (item, failure) in zip(group, finish(group.map(\.copy))) {
                if failure != .copyGone { restored.append(item.move.original) }
                if let failure { skipped.append(UndoSkip(url: item.move.moved, reason: failure.reason)) }
            }
            group = []
        }
        for move in moves {
            do {
                guard !gate.isClosed else { throw Failure.stopped }
                if let copy = try place(move.moved, at: move.original, move.modes, beforeLarge: finishGroup) {
                    group.append((move, copy))
                } else {
                    restored.append(move.original)
                }
            } catch {
                let reason = (error as? Failure)?.reason ?? .moveFailed
                skipped.append(UndoSkip(url: move.moved, reason: reason))
            }
            if PlacedCopy.isEnough(group.map(\.copy)) { finishGroup() }
        }
        finishGroup()
        return (restored, skipped)
    }

    /// Nil when it is back with a rename.
    private func place(_ moved: URL, at original: URL, _ modes: SavedModes?, beforeLarge: () -> Void = {})
        throws(Failure) -> PlacedCopy?
    {
        guard !HiddenCopy.isLocked(moved) else { throw .locked }
        let place = HiddenCopy.place(original)
        guard let code = ExclusiveRename.rename(moved, to: place) else { return nil }
        guard code == EXDEV else { throw .notMoved(errno: code) }
        let stamp: FileStamp
        do {
            stamp = try HiddenCopy.stamp(moved)
        } catch {
            throw .unreadable(errno: error.code)
        }
        if PlacedCopy.isLarge(stamp) { beforeLarge() }
        try copy(moved, to: place, modes)
        return PlacedCopy(original: moved, place: place, stamp: stamp)
    }

    private func finish(_ copies: [PlacedCopy]) -> [Failure?] {
        PlacedCopy.finish(copies, flush: flush, trash: trash).map { outcome in
            switch outcome {
            case .trashed: nil
            case .changed: .changed
            case .copyGone: .copyGone
            case .notSaved, .unreadable, .trashRefused: .copyLeft
            }
        }
    }

    private func copy(_ moved: URL, to place: URL, _ modes: SavedModes?) throws(Failure) {
        let hidden = HiddenCopy.newPlace(in: place.deletingLastPathComponent())
        records.add(hidden)
        do throws(Failure) {
            try fill(hidden, from: moved, modes)
            if let code = HiddenCopy.unlocked(hidden, { ExclusiveRename.rename(hidden, to: place) }) {
                throw Failure.notMoved(errno: code)
            }
            records.remove(hidden)
        } catch {
            records.discard(hidden)
            throw error
        }
    }

    private func fill(_ hidden: URL, from moved: URL, _ modes: SavedModes?) throws(Failure) {
        if let failure = HiddenCopy.make(hidden, of: moved, isStopped: { [gate] in gate.isClosed }) {
            throw failure.code == ECANCELED ? .stopped : .notMoved(errno: failure.code)
        }
        if let code = HiddenCopy.settle(hidden, like: moved) { throw .notMoved(errno: code) }
        guard let summary = TreeSummary.read(moved), TreeSummary.read(hidden) == summary else {
            throw .notMoved(errno: EIO)
        }
        modes?.apply(to: hidden)
    }
}

extension MoveBack.Failure {
    var reason: UndoSkipReason {
        switch self {
        case .notMoved, .stopped, .copyGone: .moveFailed
        case .copyLeft: .copyLeft
        case .changed: .changedMeanwhile
        case .locked: .locked
        case .unreadable: .unreadable
        }
    }
}
