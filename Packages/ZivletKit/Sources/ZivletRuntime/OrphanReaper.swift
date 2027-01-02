import Darwin
import Foundation
import ZivletCore
import ZivletEngineKit
import os

/// The process facts the reaper needs, injectable for tests.
public protocol ProcessInspecting: Sendable {
    func isAlive(_ pid: Int32) -> Bool
    func executablePath(_ pid: Int32) -> String?
    /// When the process started, in microseconds since 1970; nil when it is gone or cannot be read.
    func startTime(_ pid: Int32) -> UInt64?
    func killGroup(_ pgid: Int32)
}

public struct SystemProcesses: ProcessInspecting {
    public init() {}

    public func isAlive(_ pid: Int32) -> Bool { kill(pid, 0) == 0 || errno == EPERM }

    public func executablePath(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    public func startTime(_ pid: Int32) -> UInt64? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard pid > 0, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
    }

    public func killGroup(_ pgid: Int32) { killpg(pgid, SIGKILL) }
}

/// Launch-time cleanup: for each record whose owner is gone, kill the helper's process group if
/// that PID is still the recorded process (path and start time), delete the hidden staged file and its folder, then the
/// record.
public struct OrphanReaper: Sendable {
    public struct Report: Sendable, Equatable {
        public let killed: Int
        public let removedFiles: Int
    }

    let store: JobRecordStore
    let processes: any ProcessInspecting
    let currentPID: Int32

    public init(
        store: JobRecordStore = JobRecordStore(), processes: any ProcessInspecting = SystemProcesses(),
        currentPID: Int32 = getpid()
    ) {
        self.store = store
        self.processes = processes
        self.currentPID = currentPID
    }

    /// How long the record of a folder that cannot be cleaned is kept: a drive that has not been back for 90 days
    /// is taken to be gone for good. What is on it then stays there.
    static let longestKept: TimeInterval = 90 * 24 * 60 * 60

    func reap(now: Date = Date()) -> Report { reap(staleRecords(), now: now) }

    private func reap(_ stale: [JobRecord], now: Date) -> Report {
        var killed = 0
        var removed = 0
        for record in stale {
            if isStillTheHelper(record) {
                processes.killGroup(record.childPID ?? 0)
                killed += 1
            }
            let cleanup = Self.removeStaging(record.stagedFile, volume: record.volume)
            if cleanup == .removed { removed += 1 }
            if cleanup != .unfinished || isTooOld(record, now) { store.remove(record.job) }
        }
        return Report(killed: killed, removedFiles: removed)
    }

    /// The launch's clean-up, called before any job can start. The records are read here, from the user's own caches;
    /// the rest waits for disks and mounts that may not answer, so it runs elsewhere, each record by itself: one that
    /// hangs holds up no other. Only the records read here are ever acted on. A job started later has an ID, a
    /// record and a staging folder of its own, so this cannot touch it. `done` is called once for each record.
    public func reapInBackground(done: @escaping @Sendable (Report) -> Void) {
        for record in staleRecords() {
            DispatchQueue.global(qos: .utility).async { done(reap([record], now: Date())) }
        }
    }

    /// The clean-up of a process that must end now, whose jobs did not stop in time: its own records only, for at most
    /// `limit`.
    public func reapOwn(within limit: DispatchTimeInterval) {
        let own = store.all().filter { $0.ownerPID == currentPID }
        let group = DispatchGroup()
        for record in own {
            DispatchQueue.global(qos: .userInitiated).async(group: group) { _ = reap([record], now: Date()) }
        }
        _ = group.wait(timeout: .now() + limit)
    }

    private func staleRecords() -> [JobRecord] {
        store.all().filter { $0.ownerPID == currentPID || !processes.isAlive($0.ownerPID) }
    }

    private func isTooOld(_ record: JobRecord, _ now: Date) -> Bool {
        guard let written = store.written(record.job) else { return false }
        return now.timeIntervalSince(written) > Self.longestKept
    }

    /// PID, executable path and start time must all match: a PID reused by another process, even another ffmpeg,
    /// is left alone, and so is any record that lacks one of the three. A sandboxed helper starts as
    /// `sandbox-exec` and then executes ffmpeg or ffprobe in the same process, so a record of the launcher
    /// also matches a process now running one of those helpers.
    func isStillTheHelper(_ record: JobRecord) -> Bool {
        guard let pid = record.childPID, pid > 0, let path = record.childPath, let start = record.childStart,
            processes.startTime(pid) == start, let now = processes.executablePath(pid)
        else { return false }
        guard path == HelperSandbox.launcher.path, now != path else { return now == path }
        return Self.helperNames.contains((now as NSString).lastPathComponent)
    }

    static let helperNames: Set<String> = ["ffmpeg", "ffprobe"]

    enum Cleanup {
        case removed, nothingThere
        /// Something may be left, or its drive is away: the record is needed at a later launch.
        case unfinished
    }

    /// Only hidden staging entries are ever deleted: the file and its temporary siblings, or the staged folder with its
    /// items, inside a `.zivlet-<job>` folder and that folder, or a hidden staged file left by an
    /// older version. Nothing is looked at while the path leads to another volume than the job's: that one is away.
    /// When the job's `volume` is not known, finding the entry, whose name holds the job's own ID, shows it is the
    /// right one; not finding it shows nothing.
    static func removeStaging(_ stagedFile: URL, volume: UUID?) -> Cleanup {
        do {
            // On the boot volume, so it can go even while the destination's drive is away.
            try PrivateInput.removeAway(for: stagedFile)
        } catch {
            Publisher.logger.error("Input copy not removed: \(error.logDescription, privacy: .public)")
            return .unfinished
        }
        let entry = StagingDirectory.folder(of: stagedFile) ?? stagedFile
        if let volume, VolumeIdentity.of(entry.deletingLastPathComponent()) != volume { return .unfinished }
        let nothingFound = volume == nil ? Cleanup.unfinished : .nothingThere
        guard let folder = StagingDirectory.folder(of: stagedFile) else {
            guard isStagingName(stagedFile.lastPathComponent) else { return .nothingThere }
            if unlink(stagedFile.path) == 0 { return .removed }
            return StagingDirectory.isGone(stagedFile) ? nothingFound : .unfinished
        }
        // What the app held may be there without the staging folder.
        guard
            ([folder] + [StagingDirectory.heldFolder(of: stagedFile)].compactMap(\.self))
                .contains(where: { !StagingDirectory.isGone($0) })
        else { return nothingFound }
        do {
            try StagingDirectory.remove(stagedFile)
            return .removed
        } catch {
            Publisher.logger.error("Staging not removed: \(error.logDescription, privacy: .public)")
            return .unfinished
        }
    }

    static func isStagingName(_ name: String) -> Bool {
        name.hasPrefix(Publisher.stagingPrefix)
    }
}
