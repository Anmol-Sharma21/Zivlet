import Darwin
import Foundation
import ZivletCore
import ZivletEngineKit
import os

/// The hidden copies being made, each written down before it is there: after a crash the next launch removes exactly
/// those. `<Caches>/app.zivlet.Zivlet/Copies/<the copy's UUID>.json`.
public struct HiddenCopyRecords: Sendable {
    struct Record: Codable, Equatable {
        let copy: URL
        let ownerPID: Int32
        /// Nil when the drive has no UUID.
        let volume: UUID?
    }

    private static let suffix = ".json"
    /// As for a job's record: a drive that has not been back for 90 days is taken to be gone for good.
    private static let longestKept = OrphanReaper.longestKept
    private let directory: URL

    public init(
        directory: URL = .cachesDirectory.appending(path: "app.zivlet.Zivlet/Copies", directoryHint: .isDirectory)
    ) {
        self.directory = directory
    }

    /// Nil when it is written, else `errno`. The copy is made all the same: files must be able to leave a full disk. Only
    /// after a crash does such a copy then stay.
    @discardableResult public func add(_ copy: URL) -> Int32? {
        guard let file = file(of: copy) else { return EINVAL }
        let volume = VolumeIdentity.of(copy.deletingLastPathComponent())
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(Record(copy: copy, ownerPID: getpid(), volume: volume))
                .write(to: file, options: .atomic)
            return nil
        } catch {
            HiddenCopy.logger.error("A copy's record is not written: \(String(describing: error), privacy: .private)")
            return (error as? CocoaError)?.code == .fileWriteOutOfSpace ? ENOSPC : EIO
        }
    }

    public func remove(_ copy: URL) {
        if let file = file(of: copy) { unlink(file.path) }
    }

    /// Removes a copy that failed, and its record with it. False when something of it stays, and then the record does too.
    @discardableResult public func discard(_ copy: URL) -> Bool {
        do {
            try HiddenCopy.remove(copy)
            remove(copy)
            return true
        } catch {
            HiddenCopy.logger.error("A hidden copy stays: \(error.logDescription, privacy: .public)")
            return false
        }
    }

    func all() -> [Record] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasSuffix(Self.suffix) }.compactMap { name in
            guard let data = try? Data(contentsOf: directory.appending(path: name)),
                let record = try? JSONDecoder().decode(Record.self, from: data),
                file(of: record.copy)?.lastPathComponent == name
            else { return nil }
            return record
        }
    }

    /// Removes what earlier Zivlets left, each in the background: a drive may not answer. Called before a copy can start.
    public func removeLeftovers(isAlive: (Int32) -> Bool = SystemProcesses().isAlive) {
        for record in all() where record.ownerPID == getpid() || !isAlive(record.ownerPID) {
            DispatchQueue.global(qos: .utility).async { removeLeftover(record) }
        }
    }

    /// The record stays while the copy's drive is away or the copy cannot be removed.
    func removeLeftover(_ record: Record, now: Date = Date()) {
        if remains(record), !isTooOld(record, now) { return }
        remove(record.copy)
    }

    private func remains(_ record: Record) -> Bool {
        guard VolumeIdentity.of(record.copy.deletingLastPathComponent()) == record.volume else { return true }
        // A drive without a UUID cannot be told from what is there while it is away.
        if record.volume == nil, StagingDirectory.isGone(record.copy) { return true }
        return !discard(record.copy)
    }

    private func isTooOld(_ record: Record, _ now: Date) -> Bool {
        guard let file = file(of: record.copy),
            let written = try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
        else { return false }
        return now.timeIntervalSince(written) > Self.longestKept
    }

    /// Only for a name that `HiddenCopy` gives.
    private func file(of copy: URL) -> URL? {
        let name = copy.lastPathComponent
        guard name.hasPrefix(HiddenCopy.prefix),
            let id = UUID(uuidString: String(name.dropFirst(HiddenCopy.prefix.count)))
        else { return nil }
        return directory.appending(path: id.uuidString + Self.suffix, directoryHint: .notDirectory)
    }
}
