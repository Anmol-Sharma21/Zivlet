import Darwin
import Foundation
import ZivletCore
import ZivletEngineKit

/// Whether RAR files are a whole set, in order, and how to read them as one archive. libarchive does not always
/// say when some are missing, so each is asked which part it is and whether more come after it.
enum RarSet {
    /// A set that was found whole.
    struct Layout {
        /// What to read of each file, one after the other: the blocks between the first one and the last one, which only
        /// say that this is a part. libarchive stops at version 4's last block wherever it comes between two files, and
        /// looks for version 5's next part only where 512 bytes are left.
        /// Empty for a file that is no volume: libarchive reads it itself.
        let parts: [Range<Int64>]
        /// Every file, in order; for one that goes on in other volumes, what the last one says.
        let files: [RarFile?]
        /// Where each file of a set is over.
        var ends: [Int64] = []

        /// Whether anything stands behind the end of one of them.
        func isFollowed(_ files: [Int32], _ flag: CancellationFlag) throws(JobError) -> Bool {
            for (file, end) in zip(files, ends) where end < .max {
                if try ZeroBytes.areFollowed(in: file, from: end, flag) { return true }
            }
            return false
        }

        /// libarchive has to find as many files as begin in the archive.
        func checkAllArrived(_ count: Int) throws(JobError) {
            guard count >= files.count else { throw .unsupportedInput(.archiveDamaged) }
        }

        /// The file that libarchive found as number `index`, when it is the one the blocks tell of.
        private func file(_ index: Int, size: Int64?) -> RarFile? {
            guard files.indices.contains(index), let file = files[index], size == nil || size == file.size else {
                return nil
            }
            return file
        }

        func expected(_ index: Int, size: Int64?) -> EntryCheck.Expected {
            guard let file = file(index, size: size) else { return .unknown }
            guard file.isStored else { return .byLibrary }
            return file.checksum.map { .crc32($0) } ?? .unknown
        }

        /// Whether a file has no data but names another with the same. libarchive tells only that it has no size.
        func isReference(_ index: Int, size: Int64?) -> Bool { size == nil && file(index, size: nil)?.size != nil }
    }

    private struct Volume {
        var number: Int?
        let isFirst: Bool
        /// Without a last block a part was cut off, and so nothing says that it is the last part.
        var hasNext = true
        /// The first block after the one that says which part this is.
        let start: Int64
        var end = Int64.max
        /// The first byte behind the last block.
        var next = Int64.max
        /// The files that have data in it. Nil where a block was cut short.
        var files: [RarFile?] = []
        /// Its first file began in the part before. Nil without files.
        var isContinued: Bool?
        /// Its last file goes on in the next part.
        var continues = false
    }

    private enum Kind { case single([RarFile?]), volume(Volume), encrypted }

    private static let main4: UInt64 = 0x73
    private static let main5: UInt64 = 1
    private static let encryption5: UInt64 = 4
    /// Flags of version 4's first and last block.
    private static let isVolume4: UInt64 = 1
    private static let isEncrypted4: UInt64 = 0x80
    private static let isFirst4: UInt64 = 0x100
    private static let hasNext4: UInt64 = 1
    private static let hasChecksum4: UInt64 = 2
    private static let hasNumber4: UInt64 = 8
    private static let checksumBytes4 = 4
    private static let numberBytes4 = 2
    /// Flags of version 5's.
    private static let isVolume5: UInt64 = 1
    private static let hasNumber5: UInt64 = 2
    private static let hasNext5: UInt64 = 1
    private static let maxBlocks = ArchiveLimits.maxEntries * 2

    /// `files` are open, in the order they will be read, and called `names`. One file that is no volume is left to
    /// libarchive, whatever it is.
    static func check(_ files: [Int32], names: [String], flag: CancellationFlag) throws(JobError) -> Layout {
        var volumes: [Volume] = []
        for file in files {
            switch try kind(of: file, flag) {
            case .volume(let volume): volumes.append(volume)
            case .encrypted: throw .unsupportedEncryption
            case .single(let contents):
                guard files.count > 1 else { return Layout(parts: [], files: contents) }
                throw .unsupportedInput(.missingParts)
            }
        }
        guard isWhole(volumes), goesOn(volumes), areNumbered(volumes, names) else {
            throw .unsupportedInput(.missingParts)
        }
        let parts = volumes.enumerated().map { index, volume in
            (index == 0 ? 0 : volume.start)..<(index == volumes.count - 1 ? .max : max(volume.start, volume.end))
        }
        return Layout(parts: parts, files: joined(volumes), ends: volumes.map(\.next))
    }

    private static func joined(_ volumes: [Volume]) -> [RarFile?] {
        volumes.reduce(into: []) { files, volume in
            if volume.isContinued == true { files.removeLast() }
            files += volume.files
        }
    }

    private static func isWhole(_ volumes: [Volume]) -> Bool {
        volumes.enumerated().allSatisfy { index, volume in
            (volume.number ?? index) == index && volume.isFirst == (index == 0)
                && volume.hasNext == (index < volumes.count - 1)
        }
    }

    /// Whether each part goes on with the file that the one before did not finish, and with nothing else.
    private static func goesOn(_ volumes: [Volume]) -> Bool {
        var isOpen = false
        for volume in volumes {
            guard let isContinued = volume.isContinued else { continue }
            guard isContinued == isOpen else { return false }
            isOpen = volume.continues
        }
        return !isOpen
    }

    /// Older programs put no number in a part. What the files are called can be wrong, but when every name has a number
    /// and one of them is missing, so is a part.
    private static func areNumbered(_ volumes: [Volume], _ names: [String]) -> Bool {
        guard volumes.contains(where: { $0.number == nil }) else { return true }
        let parts = names.compactMap { RARVolumeName(fileName: $0)?.part }
        guard parts.count == volumes.count else { return true }
        return zip(parts, parts.dropFirst()).allSatisfy { $1 - $0 == 1 }
    }

    private static func kind(of file: Int32, _ flag: CancellationFlag) throws(JobError) -> Kind {
        guard let (version, start) = RarBlocks.start(of: file),
            let first = RarBlocks.block(version, file, at: start)
        else { return .single([]) }
        if version == .five, first.kind == encryption5 { return .encrypted }
        guard let volume = volume(first, version) else {
            return .single(try surveyed(Volume(isFirst: true, start: first.next), file, version, flag).files)
        }
        if version == .four, first.flags & isEncrypted4 != 0 { return .encrypted }
        return .volume(try surveyed(volume, file, version, flag))
    }

    /// Which part of a set the first block says this is; nil when it is none.
    private static func volume(_ block: RarBlocks.Block, _ version: RarBlocks.Version) -> Volume? {
        if version == .four {
            guard block.kind == main4, block.flags & isVolume4 != 0 else { return nil }
            return Volume(isFirst: block.flags & isFirst4 != 0, start: block.next)
        }
        var fields = block.fields
        guard block.kind == main5, let flags = RarBlocks.variableNumber(&fields), flags & isVolume5 != 0 else {
            return nil
        }
        // The first part has no number.
        let number = flags & hasNumber5 == 0 ? 0 : RarBlocks.variableNumber(&fields).flatMap { Int(exactly: $0) }
        return Volume(number: number ?? .max, isFirst: number == 0, start: block.next)
    }

    /// The volume with what its other blocks say.
    private static func surveyed(
        _ volume: Volume, _ file: Int32, _ version: RarBlocks.Version, _ flag: CancellationFlag
    ) throws(JobError) -> Volume {
        var found = volume
        var place = volume.start
        for _ in 0..<maxBlocks {
            if flag.isCancelled { throw .cancelled }
            guard let block = RarBlocks.block(version, file, at: place) else { return found }
            switch block.role(version) {
            case .end:
                (found.end, found.next) = (place, block.next)
                return ended(found, block, version)
            case .file(let isContinued, let continues):
                found.files.append(RarFile(block, version))
                found.isContinued = found.isContinued ?? isContinued
                found.continues = continues
            case .other: break
            }
            guard block.next > place else { return found }
            place = block.next
        }
        return found
    }

    private static func ended(_ volume: Volume, _ block: RarBlocks.Block, _ version: RarBlocks.Version) -> Volume {
        var ended = volume
        guard version == .four else {
            var fields = block.fields
            ended.hasNext = (RarBlocks.variableNumber(&fields) ?? 0) & hasNext5 != 0
            return ended
        }
        ended.hasNext = block.flags & hasNext4 != 0
        let number = block.fields.dropFirst(block.flags & hasChecksum4 != 0 ? checksumBytes4 : 0).prefix(numberBytes4)
        if block.flags & hasNumber4 != 0, number.count == numberBytes4 { ended.number = Int(RarBlocks.number(number)) }
        return ended
    }
}
