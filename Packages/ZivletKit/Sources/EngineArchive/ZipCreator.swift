import Darwin
import Foundation
import ZivletCore
import ZivletEngineKit

/// LOCK on any files: files and folders into one new AES-256 ZIP. The items are only read. Every name goes through
/// `ArchiveEntryPolicy`, so Zivlet can read back what it makes; the finished ZIP is read from end to end before it is
/// returned.
public struct ZipCreator: ArchiveCreating {
    private let watchdog: ArchiveWatchdog

    public init(watchdog: ArchiveWatchdog = .off) { self.watchdog = watchdog }

    public func create(
        _ job: ArchiveCreateJob, in workspace: JobWorkspace, context: ExecutionContext, secrets: JobSecrets?
    ) async throws(JobError) -> StagedOutput {
        guard let lock = try ArchiveEngine.passwords(for: .lock(.aes256), secrets).lock else {
            throw .passwordRequired
        }
        let staged = workspace.stagedFile
        return try await ArchiveEngine.blocking(watchdog) { flag throws(JobError) in
            let writer = try LibArchiveWriter(staged, .zip, lock: lock, byteLimit: context.outputByteLimit)
            let skipped = try ZipPacker(writer: writer, flag: flag, progress: context.progress).run(job.members)
            let byteCount = try writer.finish()
            do throws(JobError) {
                try ArchiveCheck.run(staged, .zip, lock: lock, flag: flag)
            } catch {
                throw error == .cancelled ? error : .verificationFailed(ArchiveEngine.verifyMessage)
            }
            return StagedOutput(
                format: .zip, url: staged, byteCount: byteCount, skipped: skipped.isEmpty ? nil : skipped)
        }
    }
}

/// Writes the items of one job into one ZIP.
private final class ZipPacker {
    private static let permissionBits: mode_t = 0o777
    private static let blockBytes = 1 << 20

    private let writer: LibArchiveWriter
    private let flag: CancellationFlag
    private let progress: ProgressSink
    private var policy = ArchiveEntryPolicy(root: URL(filePath: "/"))
    private var written: [ArchiveDestination] = []
    /// The links, which come last: only then is known what they can lead to.
    private var links: [DiskWalk.Item] = []
    private var block = [UInt8](repeating: 0, count: blockBytes)
    private var readBytes: Int64 = 0
    private var totalBytes: Int64 = 0
    /// Folders in which another volume is mounted: what is on it is not the folder's.
    private var mountCount = 0
    /// Files with nothing but a resource fork, which a ZIP has no place for.
    private var emptiedCount = 0

    init(writer: LibArchiveWriter, flag: CancellationFlag, progress: ProgressSink) {
        self.writer = writer
        self.flag = flag
        self.progress = progress
    }

    /// Lists everything first: how much there is to read, and that there is something to lock.
    func run(_ members: [URL]) throws(JobError) -> SkippedItems {
        let lists = try list(members)
        totalBytes = lists.joined().reduce(0) { $0 + Self.size($1) }
        for (member, items) in zip(members, lists) {
            guard let top = items.first else { continue }
            let walk = try DiskWalk(again: member, as: top.info)
            for item in items { try add(item, from: walk) }
        }
        for link in try policy.finishLinks(among: written) {
            try writeEmpty(.symlink(link.target), at: link.destination, links[link.number])
        }
        guard readBytes > 0 else { throw .unsupportedInput(.nothingToLock) }
        return policy.skipped.adding(.special, count: mountCount).adding(.empty, count: emptiedCount)
    }

    private func list(_ members: [URL]) throws(JobError) -> [[DiskWalk.Item]] {
        var isFolder: [Bool] = []
        for member in members { isFolder.append(try DiskWalk(member).isFolder) }
        let tops = ArchiveMemberNames.tops(
            zip(members, isFolder).map { (name: $0.lastPathComponent, isFolder: $1) })
        var lists: [[DiskWalk.Item]] = []
        var count = 0
        for (member, top) in zip(members, tops) {
            lists.append(
                try DiskWalk(member).items(as: top, limit: ArchiveLimits.maxEntries - count, flag: flag))
            count += lists.last?.count ?? 0
        }
        return lists
    }

    private static func size(_ item: DiskWalk.Item) -> Int64 { kind(item) == .file ? Int64(item.info.st_size) : 0 }

    private static func kind(_ item: DiskWalk.Item) -> ArchiveEntry.Kind {
        switch item.info.st_mode & S_IFMT {
        case S_IFREG: .file
        case S_IFDIR: .folder
        case S_IFLNK: .symlink
        case S_IFIFO: .fifo
        case S_IFSOCK: .socket
        case S_IFBLK: .blockDevice
        default: .characterDevice
        }
    }

    private func add(_ item: DiskWalk.Item, from walk: DiskWalk) throws(JobError) {
        if flag.isCancelled { throw .cancelled }
        guard item.info.st_dev == walk.info.st_dev else {
            mountCount += 1
            return
        }
        let entry = ArchiveEntry(
            path: Array(item.names.joined(separator: "/").utf8), kind: Self.kind(item), mode: item.info.st_mode,
            size: Self.size(item), linkTarget: item.linkTarget)
        switch try policy.decide(entry) {
        case .write(let destination) where destination.isFolder: try writeEmpty(.folder, at: destination, item)
        case .write(let destination): try writeFile(item, to: destination, from: walk)
        case .link: links.append(item)
        case .copy, .skip: return
        }
    }

    private func writeEmpty(
        _ content: LibArchiveWriter.Item.Content, at destination: ArchiveDestination, _ item: DiskWalk.Item
    ) throws(JobError) {
        try begin(content, at: destination, item)
        try writer.endEntry()
    }

    private func begin(
        _ content: LibArchiveWriter.Item.Content, at destination: ArchiveDestination, _ item: DiskWalk.Item
    ) throws(JobError) {
        try writer.begin(
            .init(
                path: destination.relativePath, content: content,
                permissions: UInt16(item.info.st_mode & Self.permissionBits), modified: item.info.st_mtimespec))
        written.append(destination)
    }

    /// The header says how long the file is before its data comes, so one that changes meanwhile ends the job.
    private func writeFile(_ item: DiskWalk.Item, to destination: ArchiveDestination, from walk: DiskWalk)
        throws(JobError)
    {
        let file = try walk.descriptor(of: item.path)
        defer { close(file) }
        let size = Self.size(item)
        try checkUnchanged(file, item)
        if size == 0, fgetxattr(file, XATTR_RESOURCEFORK_NAME, nil, 0, 0, 0) > 0 { emptiedCount += 1 }
        var position: Int64 = 0
        repeat {
            if flag.isCancelled { throw .cancelled }
            let count = try read(file, at: position)
            if position == 0 {
                let sample = Data(block.prefix(min(count, StoreHeuristic.sampleBytes)))
                let isStored = StoreHeuristic.shouldStore(name: item.names.last ?? "", sample: sample)
                try begin(.file(size: size, isStored: isStored), at: destination, item)
            }
            position += Int64(count)
            guard count > 0 || position == size, position <= size else { throw .unsupportedInput(.unreadable) }
            // Typed throws do not pass through `withUnsafeBytes`.
            try block.withUnsafeBytes { bytes in
                Result { () throws(JobError) in
                    try writer.write(UnsafeRawBufferPointer(rebasing: bytes[..<count]))
                }
            }.get()
            readBytes += Int64(count)
            progress.report(min(1, Double(readBytes) / Double(totalBytes)))
        } while position < size
        try checkUnchanged(file, item)
        try writer.endEntry()
    }

    private func read(_ file: Int32, at position: Int64) throws(JobError) -> Int {
        while true {
            let count = block.withUnsafeMutableBytes { pread(file, $0.baseAddress, $0.count, position) }
            if count >= 0 { return count }
            guard errno == EINTR else { throw .unsupportedInput(.unreadable) }
        }
    }

    private func checkUnchanged(_ file: Int32, _ item: DiskWalk.Item) throws(JobError) {
        var now = stat()
        let was = item.info
        guard fstat(file, &now) == 0, now.st_ino == was.st_ino, now.st_dev == was.st_dev, now.st_size == was.st_size,
            now.st_mtimespec.tv_sec == was.st_mtimespec.tv_sec, now.st_mtimespec.tv_nsec == was.st_mtimespec.tv_nsec
        else { throw .unsupportedInput(.unreadable) }
    }
}
