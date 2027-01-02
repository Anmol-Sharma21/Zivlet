import CArchive
import Darwin
import ZivletCore

/// What libarchive said when a call failed, and the job error it means: first what is known of the entry and
/// the password, then the message. Tests pin each message against archives made for them, so a new version of the library
/// that words one differently fails there. The message itself goes no further: it can hold a name from the archive.
struct LibArchiveError: Equatable {
    /// How the entry being read is protected, and whether the job has a password.
    enum Protection: Equatable {
        case none
        case locked(hasPassword: Bool, isZipCrypto: Bool)
    }

    let code: Int32
    let message: String

    init(code: Int32, message: String) {
        self.code = code
        self.message = message
    }

    init(_ archive: OpaquePointer) {
        self.init(
            code: archive_errno(archive), message: archive_error_string(archive).map { String(cString: $0) } ?? "")
    }

    private static let unsupportedLocks = [
        "Encrypted file is unsupported", "Crypto codec not supported", "encryption support unavailable",
        "Encryption is not supported", "Reading encrypted data is not", "is encrypted, but", "Unknown encryption",
        "Unsupported encryption format", "Decryption is unsupported",
    ]
    private static let missingParts = ["subsequent volume", "multi-volume", "multivolume", "volume number"]
    /// What libarchive only warns of though the entry is right, or lacks nothing but what Zivlet does not keep.
    private static let harmless = [
        "converted", "Inconsistent", "Rockridge", "ACL", "xattr", "selinux", "fflags", "symlink type", "hdrcharset",
        "Redundant", "Mac metadata", "pax mtime", "pax atime", "pax ctime", "pax creationtime",
    ]
    private static let outOfMemory = ["Cannot allocate memory", "Out of memory", "too much memory"]
    private static let readErrors: Set<Int32> = [EIO, ENXIO, ESTALE, EACCES, EPERM, ETIMEDOUT]

    func jobError(_ protection: Protection = .none) -> JobError {
        if message.hasPrefix("Passphrase required") { return .passwordRequired }
        if isRefusedPassword { return .wrongPassword }
        if says(Self.unsupportedLocks) { return .unsupportedEncryption }
        if Self.readErrors.contains(code) { return .unsupportedInput(.unreadable) }
        if message.hasPrefix("Unsupported ZIP compression method") { return .unsupportedInput(.unsupportedCompression) }
        // ZipCrypto checks one byte of a password, so 1 in 256 wrong ones get as far as the data.
        if protection == .locked(hasPassword: true, isZipCrypto: true) { return .wrongPassword }
        if message.hasPrefix("Unrecognized archive format") { return .unsupportedInput(.unknownFormat) }
        if says(Self.missingParts) { return .unsupportedInput(.missingParts) }
        return code == ENOMEM || says(Self.outOfMemory)
            ? .unsupportedInput(.tooLarge) : .unsupportedInput(.archiveDamaged)
    }

    private var isRefusedPassword: Bool {
        message.hasPrefix("Incorrect passphrase") || message.hasPrefix("Too many incorrect")
    }

    /// The old ZIP encryption took the password, as it does for 1 wrong one in 256, and what came out is not the file:
    /// it is damaged, or has another password.
    func isBehindWeakCheck(_ protection: Protection) -> Bool {
        protection == .locked(hasPassword: true, isZipCrypto: true) && jobError(protection) == .wrongPassword
            && !isRefusedPassword
    }

    /// The error that a warning about a header stands for: files of the archive, or parts of them, were passed over.
    var loss: JobError? {
        if message.isEmpty || says(Self.harmless) { return nil }
        return message.hasPrefix("Multivolume") ? .unsupportedInput(.missingParts) : .unsupportedInput(.archiveDamaged)
    }

    private func says(_ words: [String]) -> Bool { words.contains { message.contains($0) } }
}
