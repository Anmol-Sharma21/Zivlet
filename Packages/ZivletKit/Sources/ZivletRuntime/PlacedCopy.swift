import Darwin
import Foundation
import os

/// A copy that is in its place on the other drive, with the original still where it was.
public struct PlacedCopy: Sendable {
    public enum Outcome: Sendable, Equatable {
        /// The original is in the Trash. In all other cases it is where it was.
        case trashed
        /// The drive reported an error.
        case notSaved
        /// What came in meanwhile is not in the copy.
        case changed
        case unreadable(errno: Int32)
        /// The copy is no longer there, or something else is in its place.
        case copyGone
        case trashRefused
    }

    /// Small items are saved together, since that is one step for the whole drive and may take long on a hard disk.
    private static let mostTogether = 100
    private static let longestTogether = Duration.seconds(1)

    /// From this many bytes on, an item does not keep others waiting.
    private static let large: Int64 = 64 << 20

    public let original: URL
    public let place: URL
    /// The original's, from before it was copied.
    private let stamp: FileStamp
    private let placed = ContinuousClock.now
    /// The copy's device and inode.
    private let placeID: [UInt64]?

    public init(original: URL, place: URL, stamp: FileStamp) {
        self.original = original
        self.place = place
        self.stamp = stamp
        placeID = Self.id(place)
    }

    /// Whether the originals of earlier ones should go before an item of this stamp is copied.
    public static func isLarge(_ stamp: FileStamp) -> Bool { stamp.byteCount >= large }

    private static func id(_ place: URL) -> [UInt64]? {
        var info = stat()
        guard lstat(place.path, &info) == 0 else { return nil }
        return [UInt64(UInt32(bitPattern: info.st_dev)), UInt64(info.st_ino)]
    }

    /// Whether the originals of these should now go.
    public static func isEnough(_ copies: [PlacedCopy]) -> Bool {
        guard let first = copies.first else { return false }
        return copies.count >= mostTogether || ContinuousClock.now - first.placed >= longestTogether
    }

    /// Trashes the originals once all the copies are surely saved: a lost connection or power would otherwise take both.
    /// The outcomes are in the order of `copies`.
    public static func finish(
        _ copies: [PlacedCopy], flush: HiddenCopy.Flush, trash: (URL) throws -> Void
    ) -> [Outcome] {
        guard !copies.isEmpty else { return [] }
        if let code = flush(copies.map(\.place)) {
            HiddenCopy.logger.error("Not surely saved, so the originals stay: \(code, privacy: .public)")
            return copies.map { _ in .notSaved }
        }
        return copies.map { $0.finish(trash) }
    }

    private func finish(_ trash: (URL) throws -> Void) -> Outcome {
        do {
            guard try HiddenCopy.stamp(original) == stamp else { return .changed }
        } catch {
            return .unreadable(errno: error.code)
        }
        guard let placeID, Self.id(place) == placeID else { return .copyGone }
        do {
            try trash(original)
            return .trashed
        } catch {
            HiddenCopy.logger.error("An original stays: \(String(describing: error), privacy: .private)")
            return .trashRefused
        }
    }
}
