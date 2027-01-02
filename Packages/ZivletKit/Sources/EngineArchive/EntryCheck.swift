import ZivletCore
import zlib

/// The comparison of a file's data with the archive's own checksum, where libarchive leaves it out.
struct EntryCheck {
    enum Expected {
        /// libarchive compares it, or the format has no checksum.
        case byLibrary
        case crc32(UInt32)
        /// All bytes added up.
        case sum(UInt32)
        /// Nothing that Zivlet can compare.
        case unknown
    }

    private let expected: Expected
    private var found: UInt32 = 0
    private(set) var isEmpty = true

    init(_ expected: Expected = .byLibrary) { self.expected = expected }

    mutating func add(_ bytes: UnsafeRawBufferPointer) {
        guard !bytes.isEmpty else { return }
        isEmpty = false
        switch expected {
        case .crc32:
            found = UInt32(crc32_z(uLong(found), bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count))
        case .sum: found = bytes.reduce(found) { $0 &+ UInt32($1) }
        case .byLibrary, .unknown: break
        }
    }

    /// Once all data was added. False when nobody could check it.
    func finish() throws(JobError) -> Bool {
        guard !isEmpty else { return true }
        switch expected {
        case .byLibrary: return true
        case .unknown: return false
        case .crc32(let checksum), .sum(let checksum):
            guard found == checksum else { throw .unsupportedInput(.archiveDamaged) }
            return true
        }
    }
}
