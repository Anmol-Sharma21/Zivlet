import Foundation

/// One copy that Copy to… made: where it is and its stamp right after it was made. Undo puts it in
/// the Trash only while the stamp is unchanged; the original was never touched. A folder's has a digest of what is in it
/// (`FileStamp.readOutput`); one from a history without it counts as changed.
public struct UndoCopy: Sendable, Equatable, Codable {
    public let copy: URL
    public let fileID: UInt64
    public let byteCount: Int64
    public let modified: Date
    public let contents: String?
    /// The drive it is on; nil when that has no UUID, and in older histories.
    public let volume: UUID?

    public init(copy: URL, stamp: FileStamp, volume: UUID? = nil) {
        self.copy = copy
        fileID = stamp.fileID
        byteCount = stamp.byteCount
        modified = stamp.modified
        contents = stamp.contents
        self.volume = volume
    }

    var stamp: FileStamp {
        FileStamp(fileID: fileID, byteCount: byteCount, modified: modified, contents: contents)
    }

    func located() -> UndoCopy { UndoCopy(copy: copy, stamp: stamp, volume: VolumeIdentity.holding(copy)) }
}

extension UndoPlanner {
    /// Pure, as for outputs: copies still exactly as made go to the Trash; changed or missing ones are listed.
    public static func plan(
        copies: [UndoCopy], stamp: (URL) -> FileStamp?, isAway: (URL, UUID?) -> Bool = { _, _ in false }
    ) -> UndoPlan {
        var trash: [URL] = []
        var skipped: [UndoSkip] = []
        for copy in copies {
            switch stamp(copy.copy) {
            case .none:
                let reason: UndoSkipReason = isAway(copy.copy, copy.volume) ? .driveAway : .missing
                skipped.append(UndoSkip(url: copy.copy, reason: reason))
            case .some(let current) where current == copy.stamp: trash.append(copy.copy)
            case .some(let current):
                skipped.append(UndoSkip(url: copy.copy, reason: current.isUnreadable ? .unreadable : .changed))
            }
        }
        return UndoPlan(trash: trash, skipped: skipped)
    }
}
