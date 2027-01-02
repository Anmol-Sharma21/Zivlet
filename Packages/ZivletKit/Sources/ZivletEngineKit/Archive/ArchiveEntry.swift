/// One entry as its header describes it, before anything in it is believed. Names are the raw bytes of the archive.
public struct ArchiveEntry: Sendable, Equatable {
    public enum Kind: Sendable, Equatable, CaseIterable {
        case file, folder, symlink, hardlink, fifo, characterDevice, blockDevice, socket, unknown
        /// A file without data of its own, which names another with the same.
        case reference
    }

    public let path: [UInt8]
    public let kind: Kind
    /// The mode as stored, file type and setuid bits included.
    public let mode: UInt16
    /// The size the header claims; nil when it gives none.
    public let size: Int64?
    /// The entry's own packed size; nil in solid and tar.* archives, which have none.
    public let packedSize: Int64?
    public let linkTarget: [UInt8]?
    public let isEncrypted: Bool

    public init(
        path: [UInt8], kind: Kind, mode: UInt16 = 0o644, size: Int64? = nil, packedSize: Int64? = nil,
        linkTarget: [UInt8]? = nil, isEncrypted: Bool = false
    ) {
        self.path = path
        self.kind = kind
        self.mode = mode
        self.size = size
        self.packedSize = packedSize
        self.linkTarget = linkTarget
        self.isEncrypted = isEncrypted
    }
}

/// Where an entry may be written, always inside the job's folder.
public struct ArchiveDestination: Sendable, Equatable {
    /// NFC, separated by "/", without "." or ".." parts, unique on a disk that ignores case and normalisation.
    public let relativePath: String
    public let isFolder: Bool
    /// The permission bits alone: open to the owner, closed to changes by others, no setuid, setgid or sticky bit.
    public let permissions: UInt16

    /// The names in the path. Split by bytes: "/" and a combining mark after it are one Swift `Character`.
    public var parts: [String] { relativePath.utf8.split(separator: UInt8(ascii: "/")).map { String(Substring($0)) } }

    public init(relativePath: String, isFolder: Bool, permissions: UInt16) {
        self.relativePath = relativePath
        self.isFolder = isFolder
        self.permissions = permissions
    }
}

/// Why an entry is left out.
public enum ArchiveSkipReason: Error, Sendable, Equatable, CaseIterable {
    /// An absolute path, a drive letter, a ".." part or a resource-fork path.
    case outside
    /// A control character in the name, or a name that no text could be made of, which comes as no name.
    case badName
    case tooLong
    /// A symbolic link that does not lead to an item beside it, or a hardlink to anything but a file already written.
    case link
    /// A file that only says which other file has its contents.
    case reference
    /// A FIFO, a device, a socket or something unknown.
    case node
    /// The folder itself ("./"), which needs no entry. Nothing is lost, so it is not worth a note.
    case root
    /// What macOS packs for itself: an AppleDouble companion (`._name`) or anything in `__MACOSX/`.
    case clutter
}

public enum EntryDecision: Sendable, Equatable {
    case write(ArchiveDestination)
    /// A hardlink to a file already written, which becomes a copy: published trees hold one link per file. The copied
    /// bytes count against the budget like any others, with no packed size.
    case copy(of: ArchiveDestination, to: ArchiveDestination)
    /// A symbolic link. Whether it stays shows once everything else is known (`ArchiveEntryPolicy.finishLinks`).
    case link
    case skip(ArchiveSkipReason)
}
