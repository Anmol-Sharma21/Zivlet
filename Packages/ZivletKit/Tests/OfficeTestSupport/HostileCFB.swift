import Foundation

/// A small version 3 compound file laid out by hand, sector by sector, and the ways to break it. It shares no code
/// with the engine's writer, so the reader is also tested on a layout that is not ours: the directory after the
/// streams, the FAT last, and a right-leaning sibling tree.
///
/// Sectors 0–9 hold `Big` (5,000 bytes), 10 the mini stream with `Small` (100 bytes), 11 the mini FAT, 12 and 13 the
/// directory (the root, `Big`, `Small`, the storage `Folder` with an empty `Leaf`, three unused), then the FAT.
public enum HostileCFB {
    public enum Fault: String, CaseIterable, Sendable {
        case directoryLoop, miniFATLoop, miniSectorLoop, sectorPastTheFile, freeSectorInAChain, fatCountPastTheFile
        case difatLoop, siblingLoop, rootAsAChild, storageAsItsOwnChild, entryOfKind3, secondRoot
        case streamLongerThanItsChain, streamSizeOf2GB, miniStreamShorterThanItsSize, cutAfterTheDirectory
        case cutInTheHeader, tooManyEntries, oddNameLength, noRoot
    }

    public static let big = (0..<5_000).map { UInt8(truncatingIfNeeded: $0 * 7) }
    public static let small = (0..<100).map { UInt8($0) }

    static let sector = 512
    static let endOfChain: UInt32 = 0xFFFF_FFFE
    static let free: UInt32 = 0xFFFF_FFFF
    private static let soundFAT: [UInt32] =
        (1...10).map { $0 == 10 ? endOfChain : UInt32($0) } + [endOfChain, endOfChain, 13, endOfChain]

    /// The file, sound or with one fault.
    public static func file(_ fault: Fault? = nil) -> Data {
        let sectors = streamSectors() + pieces(directory(fault))
        switch fault {
        case .directoryLoop: return assemble(sectors, fat: soundFAT.with(12, at: 13))
        case .miniFATLoop: return assemble(sectors, fat: soundFAT.with(11, at: 11))
        case .sectorPastTheFile: return assemble(sectors, fat: soundFAT.with(5_000, at: 0))
        case .freeSectorInAChain: return assemble(sectors, fat: soundFAT.with(free, at: 3))
        case .miniSectorLoop:
            let looping = padded(bytes(1 as UInt32) + bytes(0 as UInt32), sector, with: 0xFF)
            return assemble(sectors.with(looping, at: 11), fat: soundFAT)
        case .fatCountPastTheFile: return assemble(sectors, fat: soundFAT, header: Header(fatCount: 16))
        case .tooManyEntries: return longDirectory(sectors)
        case .difatLoop: return loopingDIFAT(sectors)
        case .cutAfterTheDirectory: return assemble(sectors, fat: soundFAT).prefix(15 * sector)
        case .cutInTheHeader: return assemble(sectors, fat: soundFAT).prefix(300)
        default: return assemble(sectors, fat: soundFAT)
        }
    }

    /// A sound file whose header names a data sector as the first DIFAT sector, though it holds every FAT sector
    /// itself. Nothing needs that sector, so a reader may open it.
    public static func fileWithAStrayDIFATStart() -> Data {
        assemble(
            streamSectors() + pieces(directory(nil)), fat: soundFAT, header: Header(difatStart: 0, difatCount: 1))
    }

    /// An encrypted package with no `EncryptionInfo` beside it, as rights management leaves one. It is made up: no
    /// real file of that kind was at hand.
    public static func rightsManagedFile() -> Data {
        assemble(streamSectors() + pieces(directory(nil, firstStream: "EncryptedPackage")), fat: soundFAT)
    }

    /// A sound version 3 file with rubbish in the high half of `Big`'s size.
    public static func fileWithHighSizeBits() -> Data {
        let file = [UInt8](self.file())
        let place = (1 + 12) * sector + 128 + 124
        return Data(file[..<place] + [1, 2, 3, 4] + file[(place + 4)...])
    }

    // MARK: - Parts

    struct Header {
        var directory: UInt32 = 12
        var miniFAT: UInt32 = 11
        var fatCount: UInt32?
        var difatStart = HostileCFB.endOfChain
        var difatCount: UInt32 = 0
    }

    /// 257 directory sectors: 1,028 entries.
    private static func longDirectory(_ sectors: [[UInt8]]) -> Data {
        let more = 255
        let fat = soundFAT.with(14, at: 13) + (1...more).map { $0 == more ? endOfChain : UInt32(14 + $0) }
        let empty = [[UInt8]](repeating: unused, count: 4).flatMap { $0 }
        return assemble(sectors + [[UInt8]](repeating: empty, count: more), fat: fat)
    }

    /// 300 FAT sectors by the header's count, and a DIFAT sector whose link leads back to itself.
    private static func loopingDIFAT(_ sectors: [[UInt8]]) -> Data {
        let (difat, count) = (UInt32(14), 300)
        let looping = ([UInt32](repeating: 20, count: 127) + [difat]).flatMap { bytes($0) }
        let filler = [[UInt8]](repeating: [UInt8](repeating: 0, count: sector), count: count)
        return assemble(
            sectors + [looping] + filler,
            fat: soundFAT + [0xFFFF_FFFC] + [UInt32](repeating: free, count: count),
            header: Header(fatCount: UInt32(count), difatStart: difat, difatCount: 2))
    }

    static func bytes<Value: FixedWidthInteger>(_ value: Value) -> [UInt8] {
        withUnsafeBytes(of: value.littleEndian, Array.init)
    }

    static func padded(_ bytes: [UInt8], _ count: Int, with fill: UInt8 = 0) -> [UInt8] {
        bytes + [UInt8](repeating: fill, count: count - bytes.count)
    }

    static func pieces(_ bytes: [UInt8]) -> [[UInt8]] {
        stride(from: 0, to: bytes.count, by: sector).map { Array(bytes[$0..<($0 + sector)]) }
    }

    private static func streamSectors() -> [[UInt8]] {
        let miniFAT = padded(bytes(1 as UInt32) + bytes(endOfChain), sector, with: 0xFF)
        return pieces(padded(big, 10 * sector)) + [padded(small, sector), miniFAT]
    }

    static func entry(
        _ name: String, kind: UInt8, left: UInt32 = free, right: UInt32 = free, child: UInt32 = free,
        start: UInt32 = 0, size: UInt32 = 0, nameLength: UInt16? = nil
    ) -> [UInt8] {
        let units = name.utf16.flatMap { bytes($0) }
        var entry = padded(units, 64) + bytes(nameLength ?? UInt16(units.count + 2)) + [kind, 1]
        entry += bytes(left) + bytes(right) + bytes(child) + [UInt8](repeating: 0, count: 36)
        return entry + bytes(start) + bytes(size) + bytes(0 as UInt32)
    }

    static let unused =
        [UInt8](repeating: 0, count: 68) + [UInt8](repeating: 0xFF, count: 12) + [UInt8](repeating: 0, count: 48)

    private static func directory(_ fault: Fault?, firstStream: String = "Big") -> [UInt8] {
        let bigSize: UInt32 =
            switch fault {
            case .streamLongerThanItsChain: 6_000
            case .streamSizeOf2GB: 0x7FFF_0000
            default: 5_000
            }
        let rootSize: UInt32 =
            switch fault {
            case .miniStreamShorterThanItsSize: 1_024
            case .miniSectorLoop: 512
            default: 128
            }
        let entries = [
            entry("Root Entry", kind: fault == .noRoot ? 1 : 5, child: 1, start: 10, size: rootSize),
            entry(
                firstStream, kind: 2, left: fault == .rootAsAChild ? 0 : free, right: 2, start: 0, size: bigSize,
                nameLength: fault == .oddNameLength ? 7 : nil),
            entry(
                "Small", kind: fault == .entryOfKind3 ? 3 : 2, left: fault == .siblingLoop ? 1 : free, right: 3,
                start: 0, size: fault == .miniSectorLoop ? 200 : 100),
            entry("Folder", kind: 1, child: fault == .storageAsItsOwnChild ? 3 : 4),
            entry("Leaf", kind: fault == .secondRoot ? 5 : 2, start: endOfChain),
        ]
        return entries.flatMap { $0 } + unused + unused + unused
    }

    /// The header, the sectors and a FAT after them that covers every sector, its own included.
    static func assemble(_ sectors: [[UInt8]], fat: [UInt32], header: Header = Header()) -> Data {
        var fatSectors = 1
        while fatSectors * 128 < sectors.count + fatSectors { fatSectors += 1 }
        let words = fat + [UInt32](repeating: 0xFFFF_FFFD, count: fatSectors)
        let table = padded(words.flatMap { bytes($0) }, fatSectors * sector, with: 0xFF)
        let fatCount = header.fatCount ?? UInt32(fatSectors)
        // A count beyond the real FAT names its first sector again and again, which exists.
        let spare = fatCount > 109 ? UInt32(sectors.count) : free
        let places = (0..<109).map { $0 < fatSectors ? UInt32(sectors.count + $0) : spare }

        var start: [UInt8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1] + [UInt8](repeating: 0, count: 16)
        start += [0x3E, 0, 3, 0, 0xFE, 0xFF, 9, 0, 6, 0] + [UInt8](repeating: 0, count: 10)
        let fields: [UInt32] = [
            fatCount, header.directory, 0, 4_096, header.miniFAT, 1, header.difatStart, header.difatCount,
        ]
        start += (fields + places).flatMap { bytes($0) }
        return Data(start + sectors.flatMap { $0 } + table)
    }
}

extension Array {
    /// A copy with one element changed.
    fileprivate func with(_ element: Element, at place: Int) -> [Element] {
        Array(self[..<place]) + [element] + Array(self[(place + 1)...])
    }
}
