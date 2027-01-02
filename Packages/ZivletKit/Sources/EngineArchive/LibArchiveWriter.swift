import CArchive
import Darwin
import Foundation
import ZivletCore
import ZivletEngineKit

/// One archive being written into the staged file the job claimed; use it inside one `LibArchiveSession`. Names go in
/// through the UTF-8 calls only, as the policy made them: NFC.
final class LibArchiveWriter {
    enum Kind: Equatable {
        case zip, tar, tarGzip

        init?(_ format: FormatID) {
            switch format {
            case .zip: self = .zip
            case .tar: self = .tar
            case .gz: self = .tarGzip
            default: return nil
            }
        }
    }

    /// How every file in a ZIP is locked. libarchive keeps its own copy of the password, and clears it at the end.
    struct Lock {
        let password: JobSecret
        let cipher: ZipCipher
    }

    /// What an entry's header says. There are no owners, attributes or flags to give.
    struct Item {
        enum Content: Equatable {
            /// `isStored` counts in a ZIP only.
            case file(size: Int64, isStored: Bool)
            case folder
            case symlink(String)
            case hardlink(String)
        }

        let path: String
        let content: Content
        let permissions: UInt16
        let modified: timespec
    }

    static let failedMessage = "The archive could not be written."

    private let handle: OpaquePointer
    private let file: Int32
    private let kind: Kind
    private let byteLimit: Int64?

    /// `byteLimit` is what the output may reach before the disk is too full.
    init(_ staged: URL, _ kind: Kind, lock: Lock? = nil, byteLimit: Int64?) throws(JobError) {
        let file = try Self.openStaged(staged)
        guard let handle = archive_write_new() else {
            close(file)
            throw .internalInvariant("The archive library did not start.")
        }
        self.file = file
        self.handle = handle
        self.kind = kind
        self.byteLimit = byteLimit
        try start(lock)
    }

    deinit {
        // Closing an archive that was given up would still write its end.
        archive_write_fail(handle)
        archive_write_free(handle)
        close(file)
    }

    /// The claimed file is empty, the job's own and has one link. One attempt may have written to it before.
    private static func openStaged(_ url: URL) throws(JobError) -> Int32 {
        let file = open(url.path, O_WRONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard file >= 0 else {
            throw errno == ELOOP
                ? .verificationFailed(StagedFile.replacedMessage) : .writeFailed(Self.failedMessage)
        }
        var info = stat()
        let isOurs =
            fstat(file, &info) == 0 && info.st_mode & S_IFMT == S_IFREG && info.st_uid == geteuid()
            && info.st_nlink == 1
        guard isOurs, ftruncate(file, 0) == 0 else {
            close(file)
            throw isOurs ? .writeFailed(Self.failedMessage) : .verificationFailed(StagedFile.replacedMessage)
        }
        return file
    }

    private func start(_ lock: Lock?) throws(JobError) {
        switch kind {
        case .zip:
            try configure(archive_write_set_format_zip(handle))
            try configure(archive_write_set_options(handle, "zip:hdrcharset=UTF-8"))
            if let lock { try use(lock) }
        case .tar, .tarGzip:
            try configure(archive_write_set_format_pax_restricted(handle))
            if kind == .tarGzip {
                try configure(archive_write_add_filter_gzip(handle))
                // The same input gives the same file, whenever it is made.
                try configure(archive_write_set_options(handle, "gzip:!timestamp"))
            }
        }
        try configure(archive_write_open_fd(handle, file))
    }

    private func use(_ lock: Lock) throws(JobError) {
        let name =
            switch lock.cipher {
            case .aes256: "aes256"
            case .zipCryptoWeak: "zipcrypt"
            }
        try configure(archive_write_set_options(handle, "zip:encryption=\(name)"))
        try configure(try ArchivePassword.lend(lock.password) { archive_write_set_passphrase(handle, $0) })
    }

    private func configure(_ status: Int32) throws(JobError) {
        guard status == ARCHIVE_OK else { throw .internalInvariant("The archive library refused an option.") }
    }

    /// Writes an entry's header; `write` then adds its data, and `endEntry` closes it.
    func begin(_ item: Item) throws(JobError) {
        guard let entry = archive_entry_new() else { throw .writeFailed(Self.failedMessage) }
        defer { archive_entry_free(entry) }
        archive_entry_set_pathname_utf8(entry, item.path)
        archive_entry_set_mtime(entry, item.modified.tv_sec, item.modified.tv_nsec)
        let type: mode_t
        switch item.content {
        case .file(let size, let isStored):
            type = S_IFREG
            archive_entry_set_size(entry, size)
            if kind == .zip {
                try configure(
                    isStored
                        ? archive_write_zip_set_compression_store(handle)
                        : archive_write_zip_set_compression_deflate(handle))
            }
        case .folder: type = S_IFDIR
        case .symlink(let target):
            type = S_IFLNK
            archive_entry_set_symlink_utf8(entry, target)
        case .hardlink(let target):
            type = S_IFREG
            archive_entry_set_size(entry, 0)
            archive_entry_set_hardlink_utf8(entry, target)
        }
        archive_entry_set_mode(entry, type | mode_t(item.permissions))
        // A warning here is a name the format cannot hold, which would be lost.
        try check(archive_write_header(handle, entry))
    }

    func write(_ bytes: UnsafeRawBufferPointer) throws(JobError) {
        var rest = bytes
        while !rest.isEmpty {
            let count = archive_write_data(handle, rest.baseAddress, rest.count)
            guard count > 0 else { throw failure() }
            rest = UnsafeRawBufferPointer(rebasing: rest[count...])
            try checkSize()
        }
    }

    func endEntry() throws(JobError) { try check(archive_write_finish_entry(handle)) }

    /// Writes the archive's end and returns the file's size. Nothing may be written afterwards.
    func finish() throws(JobError) -> Int64 {
        try check(archive_write_close(handle))
        var info = stat()
        guard fstat(file, &info) == 0 else { throw .writeFailed(Self.failedMessage) }
        return Int64(info.st_size)
    }

    private func check(_ status: Int32) throws(JobError) {
        guard status == ARCHIVE_OK else { throw failure() }
        try checkSize()
    }

    private func checkSize() throws(JobError) {
        if let byteLimit, archive_filter_bytes(handle, -1) >= byteLimit { throw .diskFull }
    }

    private func failure() -> JobError {
        [ENOSPC, EDQUOT].contains(archive_errno(handle)) ? .diskFull : .writeFailed(Self.failedMessage)
    }
}
