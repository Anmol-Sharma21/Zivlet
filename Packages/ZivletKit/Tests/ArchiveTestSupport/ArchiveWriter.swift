import CArchive
import Darwin
import Foundation

/// One entry for a test archive. Names and links are raw bytes, stored exactly as given.
public struct TestEntry: Sendable {
    public let path: [UInt8]
    public let type: mode_t
    public let data: Data
    public let mode: mode_t
    public let modified: Int
    public let symlink: [UInt8]?
    public let hardlink: [UInt8]?

    public init(
        path: [UInt8], type: mode_t = S_IFREG, data: Data = Data(), mode: mode_t = 0o644, modified: Int = 1_700_000_000,
        symlink: [UInt8]? = nil, hardlink: [UInt8]? = nil
    ) {
        self.path = path
        self.type = type
        self.data = data
        self.mode = mode
        self.modified = modified
        self.symlink = symlink
        self.hardlink = hardlink
    }

    public static func file(_ path: String, _ data: Data, mode: mode_t = 0o644) -> TestEntry {
        TestEntry(path: Array(path.utf8), data: data, mode: mode)
    }
    public static func file(_ path: String, _ text: String = "data", mode: mode_t = 0o644) -> TestEntry {
        file(path, Data(text.utf8), mode: mode)
    }
    public static func folder(_ path: String, mode: mode_t = 0o755) -> TestEntry {
        TestEntry(path: Array(path.utf8), type: S_IFDIR, mode: mode)
    }
    public static func symlink(_ path: String, to target: String) -> TestEntry {
        TestEntry(path: Array(path.utf8), type: S_IFLNK, mode: 0o777, symlink: Array(target.utf8))
    }
    public static func hardlink(_ path: String, to target: String) -> TestEntry {
        TestEntry(path: Array(path.utf8), hardlink: Array(target.utf8))
    }
    public static func node(_ path: String, _ type: mode_t) -> TestEntry {
        TestEntry(path: Array(path.utf8), type: type)
    }
}

public struct ArchiveWriterError: Error { public let message: String }

/// Writes test archives with libarchive's own writers.
public enum ArchiveWriter {
    public enum Format: Sendable, Equatable {
        case zip
        case zipAES(password: String)
        case zipCrypto(password: String)
        case sevenZip, cpio, iso9660
        /// pax, in one compression or none: "gzip", "bzip2", "xz", "lzma", "lzip", "zstd", "lz4", "compress".
        case tar(filter: String? = nil)
        /// The data of one file, compressed.
        case raw(filter: String)
    }

    @discardableResult
    public static func write(_ format: Format, _ entries: [TestEntry], to url: URL) throws -> URL {
        // Names count as UTF-8, which sets the ZIP's own flag for it.
        let utf8 = newlocale(LC_CTYPE_MASK, "UTF-8", nil)
        let previous = uselocale(utf8)
        defer {
            uselocale(previous)
            freelocale(utf8)
        }
        guard let archive = archive_write_new() else { throw ArchiveWriterError(message: "no writer") }
        defer { archive_write_free(archive) }
        func check(_ status: Int32) throws {
            guard status == ARCHIVE_OK || status == ARCHIVE_WARN else {
                throw ArchiveWriterError(
                    message: archive_error_string(archive).map { String(cString: $0) } ?? "status \(status)")
            }
        }
        try configure(format, archive, check)
        try check(archive_write_open_filename(archive, url.path))
        for entry in entries { try add(entry, to: archive, check) }
        try check(archive_write_close(archive))
        return url
    }

    private static func configure(_ format: Format, _ archive: OpaquePointer, _ check: (Int32) throws -> Void) throws {
        switch format {
        case .zip: try check(archive_write_set_format_zip(archive))
        case .zipAES(let password), .zipCrypto(let password):
            try check(archive_write_set_format_zip(archive))
            let isAES = format == .zipAES(password: password)
            try check(archive_write_set_options(archive, "zip:encryption=" + (isAES ? "aes256" : "zipcrypt")))
            try check(archive_write_set_passphrase(archive, password))
        case .sevenZip: try check(archive_write_set_format_7zip(archive))
        case .cpio: try check(archive_write_set_format_cpio(archive))
        case .iso9660: try check(archive_write_set_format_iso9660(archive))
        case .tar(let filter):
            try check(archive_write_set_format_pax_restricted(archive))
            if let filter { try check(archive_write_add_filter_by_name(archive, filter)) }
        case .raw(let filter):
            try check(archive_write_set_format_raw(archive))
            try check(archive_write_add_filter_by_name(archive, filter))
        }
    }

    private static func add(_ item: TestEntry, to archive: OpaquePointer, _ check: (Int32) throws -> Void) throws {
        let entry = archive_entry_new()
        defer { archive_entry_free(entry) }
        func text(_ bytes: [UInt8]) -> [CChar] { bytes.map { CChar(bitPattern: $0) } + [0] }
        archive_entry_copy_pathname(entry, text(item.path))
        archive_entry_set_mode(entry, item.type | item.mode)
        archive_entry_set_mtime(entry, item.modified, 0)
        archive_entry_set_uid(entry, 501)
        archive_entry_set_uname(entry, "somebody")
        archive_entry_set_size(entry, Int64(item.data.count))
        if let target = item.symlink { archive_entry_copy_symlink(entry, text(target)) }
        if let target = item.hardlink { archive_entry_copy_hardlink(entry, text(target)) }
        try check(archive_write_header(archive, entry))
        guard !item.data.isEmpty else { return }
        let written = item.data.withUnsafeBytes { archive_write_data(archive, $0.baseAddress, $0.count) }
        guard written == item.data.count else { throw ArchiveWriterError(message: "short write") }
    }
}

extension Data {
    /// The same bytes every time, and no compressor can make them smaller.
    public static func noise(_ count: Int, seed: UInt64 = 0x9E37_79B9_7F4A_7C15) -> Data {
        var state = seed
        return Data(
            (0..<count).map { _ in
                state ^= state << 13
                state ^= state >> 7
                state ^= state << 17
                return UInt8(truncatingIfNeeded: state >> 24)
            })
    }
}
