import CArchive
import Darwin
import Foundation
import ZivletCore
import ZivletEngineKit

/// One archive being read, entry by entry; use it inside one `LibArchiveSession`. It opens a regular file only, never
/// through a link, and hands out what the headers claim: deciding what to believe is the caller's job.
final class LibArchiveReader {
    /// One entry's header.
    struct Header {
        let entry: ArchiveEntry
        let modified: timespec?
        /// Locked with the old, weak encryption.
        let isZipCrypto: Bool
        /// How many names a cpio says this file has; 1 in every other kind.
        let linkCount: Int
    }

    /// Part of an entry's data; the bytes are libarchive's own and last until the next call.
    struct Block {
        let offset: Int64
        let bytes: UnsafeRawBufferPointer
    }

    private static let blockBytes = 64 * 1024
    /// On a Mac libarchive would apply `._` files to their items by itself and never show them; the policy must see them.
    private static let options = ["zip:!mac-ext", "tar:!mac-ext"]

    /// The archive's size on disk, all volumes together.
    let byteCount: Int64
    /// libarchive gave up on the archive: nothing more can be read from it.
    private(set) var isDead = false
    /// Where the data `read` has just finished ends, by libarchive's count: past the last block when a hole follows it.
    private(set) var dataEnd: Int64 = 0
    /// The archive was read to its end, but the mark that should be there is not, or is not the end.
    private(set) var endFlaw: SkippedItems.Reason?
    /// Files that were read whole, though nothing could tell whether their data is as it was packed.
    private(set) var uncheckedCount = 0
    /// Files that came without data, though the archive gives no size for them: it may hold what they should be.
    private var emptyCount = 0
    private var lacksSize = false
    /// The password passed the one-byte check of the old ZIP encryption, and the file's data came out wrong all the same.
    private(set) var hasSeemedToOpen = false
    private let handle: OpaquePointer
    private let file: Int32
    /// Every file of the archive; more than one for a RAR set.
    private let files: [Int32]
    private let rarSet: RarSet.Layout?
    private let flag: CancellationFlag
    /// What the compression around the archive holds; nil when there is none.
    private var unpacked: UnpackedSource?
    private let isOneFile: Bool
    private let isZip: Bool
    private var entryCount = 0
    /// Entries that are no folders.
    private var itemCount = 0
    private var check = EntryCheck()
    private var isLockedRar = false
    private var isEmptyFile = false
    /// The compression has neither an end nor a checksum, so nothing tells when a part is gone.
    private let isOldLZ4: Bool
    private let hasPassword: Bool
    private var protection = LibArchiveError.Protection.none

    init(
        _ source: URL, volumes: [URL] = [], _ set: ArchiveReaderSet, password: JobSecret? = nil,
        flag: CancellationFlag = CancellationFlag()
    ) throws(JobError) {
        let (files, byteCount) = try Self.openFiles([source] + volumes)
        guard let file = files.first, let handle = archive_read_new() else {
            files.forEach { close($0) }
            throw .internalInvariant("The archive library did not start.")
        }
        self.file = file
        self.files = files
        self.byteCount = byteCount
        self.handle = handle
        self.flag = flag
        isOneFile = set.isOneFile
        isZip = set.formats.contains(.zip)
        hasPassword = password != nil
        isOldLZ4 = set.filters == [.lz4] && OldLZ4.starts(file)
        rarSet =
            set.formats.contains(.rar)
            ? try RarSet.check(files, names: ([source] + volumes).map(\.lastPathComponent), flag: flag) : nil
        try start(set, password)
    }

    deinit {
        archive_read_free(handle)
        unpacked = nil
        files.forEach { close($0) }
    }

    private func start(_ set: ArchiveReaderSet, _ password: JobSecret?) throws(JobError) {
        try set.enable(on: handle)
        for option in Self.options where set.formats.contains(option.hasPrefix("zip") ? .zip : .tar) {
            guard archive_read_set_options(handle, option) == ARCHIVE_OK else {
                throw .internalInvariant("The archive library does not know an option.")
            }
        }
        if let password {
            let status = try ArchivePassword.lend(password) { archive_read_add_passphrase(handle, $0) }
            guard status == ARCHIVE_OK else { throw .internalInvariant("The archive library took no password.") }
        }
        guard try openArchive(set.filters) == ARCHIVE_OK else {
            let error = failure(isFatal: true)
            // A ZIP is known by its end, so one that was cut off is not recognised at all.
            guard error == .unsupportedInput(.unknownFormat), set.formats.contains(.zip), startsLikeZip else {
                throw error
            }
            throw .unsupportedInput(.archiveDamaged)
        }
        // The count includes the file itself. A compressed file in a compressed file is not what the name says, and a
        // stack of them is how small files hide huge ones.
        guard archive_filter_count(handle) == 1 else { throw .unsupportedInput(.unknownFormat) }
    }

    /// Opens the file, or what its compression holds when it should have one.
    private func openArchive(_ filters: [ArchiveReaderSet.Filter]) throws(JobError) -> Int32 {
        let bytes: any UnpackedBytes
        if files.count > 1, let rarSet {
            bytes = VolumeStream(files, parts: rarSet.parts, flag: flag)
        } else if let filter = filters.first {
            bytes =
                filter == .gzip
                ? try GzipStream(file, flag: flag)
                : try FilterStream(file, filter, byteCount: byteCount, flag: flag)
        } else {
            return archive_read_open_fd(handle, file, Self.blockBytes)
        }
        let source = UnpackedSource(bytes, archiveBytes: byteCount)
        unpacked = source
        return source.open(handle)
    }

    /// The next header, or nil after the last. A warning is no failure: the entry is there, with a flaw.
    func next() throws(JobError) -> Header? {
        protection = .none
        // libarchive is at its end already, and may not be asked again.
        if isEmptyFile { return nil }
        var raw: OpaquePointer?
        let status = archive_read_next_header(handle, &raw)
        if status == ARCHIVE_EOF {
            try unpacked?.finish()
            if isOneFile, entryCount == 0 { return emptyFile() }
            let surroundings = isZip ? try checkedDirectory().surroundings : nil
            try rarSet?.checkAllArrived(entryCount)
            if let surroundings { endFlaw = try surroundings.flaw(file, flag) } else { endFlaw = try flawAtEnd() }
            return nil
        }
        guard status == ARCHIVE_OK || status == ARCHIVE_WARN, let raw else { throw failure(status) }
        if status == ARCHIVE_WARN, let loss = LibArchiveError(handle).loss { throw loss }
        entryCount += 1
        let isEncrypted = archive_entry_is_encrypted(raw) != 0
        let isWeak = isEncrypted && isZipCrypto
        if isEncrypted { protection = .locked(hasPassword: hasPassword, isZipCrypto: isWeak) }
        isLockedRar = isEncrypted && rarSet != nil
        let entry = Self.entry(raw, isEncrypted: isEncrypted)
        // The one kind of tar entry that libarchive gives no type: the rest of a file from the part before.
        if entry.kind == .unknown, format == ARCHIVE_FORMAT_TAR { throw .unsupportedInput(.missingParts) }
        if entry.kind != .folder { itemCount += 1 }
        check = EntryCheck(expected(entry))
        lacksSize = entry.kind == .file && entry.size == nil && !isOneFile
        return Header(
            entry: isReference(entry) ? entry.asReference : entry,
            modified: Self.modified(raw) ?? (isOneFile ? unpacked?.modified : nil),
            isZipCrypto: isWeak, linkCount: isCpio ? Int(archive_entry_nlink(raw)) : 1)
    }

    /// A compression around nothing holds an empty file, for which libarchive has no entry.
    private func emptyFile() -> Header {
        entryCount = 1
        isEmptyFile = true
        return Header(
            entry: ArchiveEntry(path: [], kind: .file, mode: 0, size: 0), modified: unpacked?.modified,
            isZipCrypto: false, linkCount: 1)
    }

    private var format: Int32 { archive_format(handle) & ARCHIVE_FORMAT_BASE_MASK }
    private var isCpio: Bool { format == ARCHIVE_FORMAT_CPIO }

    private func flawAtEnd() throws(JobError) -> SkippedItems.Reason? {
        // A set was checked to have its last part, which ends with the mark.
        if files.count > 1 { return try rarSet?.isFollowed(files, flag) == true ? .trailingData : nil }
        return try ArchiveEndMark.flaw(handle, file, unpacked, itemCount: itemCount, flag)
    }

    private func expected(_ entry: ArchiveEntry) -> EntryCheck.Expected {
        if let rarSet { return rarSet.expected(entryCount - 1, size: entry.size) }
        guard archive_format(handle) == ARCHIVE_FORMAT_CPIO_SVR4_CRC else { return .byLibrary }
        return CpioChecksum.expected(file, headerAt: archive_read_header_position(handle))
    }

    private func isReference(_ entry: ArchiveEntry) -> Bool {
        guard let rarSet, entry.kind == .file else { return false }
        return rarSet.isReference(entryCount - 1, size: entry.size)
    }

    private func checkedDirectory() throws(JobError) -> ZipRecordCount.Found {
        guard let found = try ZipRecordCount.find(file, byteCount: byteCount, flag: flag), entryCount >= found.count
        else { throw .unsupportedInput(.archiveDamaged) }
        return found
    }

    /// The next part of the current entry's data, or nil at its end. Here a warning is a failure: it is how libarchive
    /// says that an AES entry's authentication code is wrong, after it has handed out the data.
    func read() throws(JobError) -> Block? {
        // libarchive hands out a stored file of version 4 as it is, still encrypted.
        if isLockedRar { throw .unsupportedEncryption }
        if isEmptyFile { return nil }
        var bytes: UnsafeRawPointer?
        var count = 0
        var offset: Int64 = 0
        let status = archive_read_data_block(handle, &bytes, &count, &offset)
        if status == ARCHIVE_EOF {
            if let failure = unpacked?.failure { throw failure }
            dataEnd = offset
            if try !check.finish() { uncheckedCount += 1 }
            if check.isEmpty, lacksSize { emptyCount += 1 }
            return nil
        }
        guard status == ARCHIVE_OK else { throw failure(status) }
        let block = UnsafeRawBufferPointer(start: bytes, count: bytes == nil ? 0 : count)
        check.add(block)
        return Block(offset: offset, bytes: block)
    }

    private var startsLikeZip: Bool {
        var start: [UInt8] = [0, 0]
        return pread(file, &start, start.count, 0) == start.count && start == Array("PK".utf8)
    }

    /// How much of the file has been read so far.
    var consumed: Int64 { unpacked?.consumed ?? max(0, archive_filter_bytes(handle, -1)) }

    /// libarchive names AES entries after their method, 99; anything else encrypted in a ZIP is ZipCrypto.
    private var isZipCrypto: Bool {
        guard format == ARCHIVE_FORMAT_ZIP,
            let name = archive_format_name(handle).map({ String(cString: $0) })
        else { return false }
        return !name.localizedCaseInsensitiveContains("aes")
    }

    /// What to tell about the archive once it was read to its end, apart from what was left out of it.
    var findings: SkippedItems {
        SkippedItems([.unchecked: uncheckedCount + (isOldLZ4 ? 1 : 0), .empty: emptyCount]).adding(
            SkippedItems(endFlaw.map { [$0: 1] } ?? [:]))
    }

    private func failure(_ status: Int32 = ARCHIVE_FATAL, isFatal: Bool = false) -> JobError {
        if isFatal || status == ARCHIVE_FATAL { isDead = true }
        if let failure = unpacked?.failure { return failure }
        let error = LibArchiveError(handle)
        // A ZIP whose directory is encrypted too is given up without a message.
        if error.message.isEmpty, archive_read_has_encrypted_entries(handle) > 0 { return .unsupportedEncryption }
        if error.isBehindWeakCheck(protection) { hasSeemedToOpen = true }
        return error.jobError(protection)
    }

    private static func openFiles(_ urls: [URL]) throws(JobError) -> ([Int32], Int64) {
        var (files, byteCount): ([Int32], Int64) = ([], 0)
        for url in urls {
            do throws(JobError) {
                let (file, size) = try openFile(url)
                files.append(file)
                byteCount += size
            } catch {
                files.forEach { close($0) }
                throw error
            }
        }
        return (files, byteCount)
    }

    private static func openFile(_ url: URL) throws(JobError) -> (Int32, Int64) {
        let file = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard file >= 0 else { throw .unsupportedInput(errno == ELOOP ? .notAFile : .unreadable) }
        var info = stat()
        guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            close(file)
            throw .unsupportedInput(.notAFile)
        }
        return (file, Int64(info.st_size))
    }
}

extension ArchiveEntry {
    /// The policy leaves it out and counts it.
    fileprivate var asReference: ArchiveEntry {
        ArchiveEntry(path: path, kind: .reference, mode: mode, size: nil, linkTarget: nil, isEncrypted: isEncrypted)
    }
}

extension LibArchiveReader {
    private static func entry(_ raw: OpaquePointer, isEncrypted: Bool) -> ArchiveEntry {
        let hardlink = bytes(archive_entry_hardlink(raw) ?? archive_entry_hardlink_utf8(raw))
        let symlink = bytes(archive_entry_symlink(raw) ?? archive_entry_symlink_utf8(raw))
        let mode = archive_entry_mode(raw)
        return ArchiveEntry(
            path: bytes(archive_entry_pathname(raw) ?? archive_entry_pathname_utf8(raw)) ?? [],
            kind: hardlink == nil ? kind(mode) : .hardlink, mode: UInt16(truncatingIfNeeded: mode),
            size: archive_entry_size_is_set(raw) != 0 ? archive_entry_size(raw) : nil,
            linkTarget: hardlink ?? symlink, isEncrypted: isEncrypted)
    }

    private static func bytes(_ text: UnsafePointer<CChar>?) -> [UInt8]? {
        text.map { Array(UnsafeRawBufferPointer(start: $0, count: strlen($0))) }
    }

    private static func kind(_ mode: mode_t) -> ArchiveEntry.Kind {
        switch mode & S_IFMT {
        case S_IFREG: .file
        case S_IFDIR: .folder
        case S_IFLNK: .symlink
        case S_IFIFO: .fifo
        case S_IFCHR: .characterDevice
        case S_IFBLK: .blockDevice
        case S_IFSOCK: .socket
        default: .unknown
        }
    }

    private static func modified(_ raw: OpaquePointer) -> timespec? {
        guard archive_entry_mtime_is_set(raw) != 0 else { return nil }
        return timespec(tv_sec: archive_entry_mtime(raw), tv_nsec: archive_entry_mtime_nsec(raw))
    }
}
