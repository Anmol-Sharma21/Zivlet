import Darwin
import Foundation

/// One item a Move put elsewhere: where it was, where it is, and its stamp right after the move.
public struct UndoMove: Sendable, Equatable, Codable {
    public let original: URL
    public let moved: URL
    public let fileID: UInt64
    public let byteCount: Int64
    public let modified: Date
    /// What the item's own drive had, when the other one keeps none.
    public let modes: SavedModes?
    /// The drive it was moved to; nil when that has no UUID, and in older histories.
    public let volume: UUID?

    public init(original: URL, moved: URL, stamp: FileStamp, modes: SavedModes? = nil, volume: UUID? = nil) {
        self.original = original
        self.moved = moved
        fileID = stamp.fileID
        byteCount = stamp.byteCount
        modified = stamp.modified
        self.modes = modes
        self.volume = volume
    }

    var stamp: FileStamp { FileStamp(fileID: fileID, byteCount: byteCount, modified: modified) }

    func located() -> UndoMove {
        UndoMove(original: original, moved: moved, stamp: stamp, modes: modes, volume: VolumeIdentity.holding(moved))
    }
}

/// What undoing a Move will do: items still exactly as moved, whose old place is free, go back.
public struct MoveUndoPlan: Sendable, Equatable {
    public let restore: [UndoMove]
    public let skipped: [UndoSkip]
}

public enum MoveUndoPlanner {
    /// Pure: `stamp` reads the moved item now (nil = missing); `occupied` says whether its old place is taken.
    public static func plan(
        _ moves: [UndoMove], stamp: (URL) -> FileStamp?, occupied: (URL) -> Bool,
        isAway: (URL, UUID?) -> Bool = { _, _ in false }
    ) -> MoveUndoPlan {
        var restore: [UndoMove] = []
        var skipped: [UndoSkip] = []
        for move in moves {
            switch stamp(move.moved) {
            case .none:
                let reason: UndoSkipReason = isAway(move.moved, move.volume) ? .driveAway : .missing
                skipped.append(UndoSkip(url: move.moved, reason: reason))
            case .some(let current) where current != move.stamp:
                skipped.append(UndoSkip(url: move.moved, reason: .changed))
            case .some where occupied(move.original):
                skipped.append(UndoSkip(url: move.moved, reason: .originalTaken))
            case .some: restore.append(move)
            }
        }
        return MoveUndoPlan(restore: restore, skipped: skipped)
    }

    /// Anything at the path, a dangling symlink included.
    public static func isOccupied(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }
}
