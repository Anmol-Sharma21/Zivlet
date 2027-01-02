import Darwin
import ZivletEngineKit

/// The blocks a RAR file is made of, without what is in them: enough to see where it ends and which part of a set it is.
/// Both versions say how long each block is, so the files themselves are stepped over.
enum RarBlocks {
    enum Version { case four, five }

    struct Block {
        let kind: UInt64
        let flags: UInt64
        /// What follows the part that every block has.
        let fields: ArraySlice<UInt8>
        /// Where the next one starts.
        let next: Int64

        func role(_ version: Version) -> Role {
            let (file, end) = version == .four ? (file4, end4) : (file5, end5)
            let (before, after) = version == .four ? (isContinued4, continues4) : (isContinued5, continues5)
            switch kind {
            case file: return .file(isContinued: flags & before != 0, continues: flags & after != 0)
            case end: return .end
            default: return .other
            }
        }
    }

    enum Role {
        /// A file, or the part of one that is in this volume: whether it began in the one before, and goes on in the next.
        case file(isContinued: Bool, continues: Bool)
        case end
        case other
    }

    private static let signature4: [UInt8] = [0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x00]
    private static let signature5: [UInt8] = [0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x01, 0x00]
    /// Checksum, kind, flags, size.
    private static let common4 = 7
    private static let file4: UInt64 = 0x74
    private static let end4: UInt64 = 0x7B
    private static let isContinued4: UInt64 = 1
    private static let continues4: UInt64 = 2
    private static let file5: UInt64 = 2
    private static let end5: UInt64 = 5
    private static let isContinued5: UInt64 = 8
    private static let continues5: UInt64 = 16
    private static let hasData4: UInt64 = 0x8000
    private static let isLarge4: UInt64 = 0x100
    /// Where a large file's block keeps the upper half of its packed size.
    private static let highSize4 = 32..<36
    private static let hasExtra5: UInt64 = 1
    private static let hasData5: UInt64 = 2
    /// More than the fields read here ever take.
    private static let readBytes = 96

    /// The version and where the first block is; nil when the file does not start as a RAR.
    static func start(of file: Int32) -> (version: Version, place: Int64)? {
        let start = bytes(file, 0, signature5.count)
        if start == signature5 { return (.five, Int64(signature5.count)) }
        return start.starts(with: signature4) ? (.four, Int64(signature4.count)) : nil
    }

    static func block(_ version: Version, _ file: Int32, at place: Int64) -> Block? {
        let bytes = bytes(file, place, readBytes)
        return version == .four ? four(bytes, place) : five(bytes, place)
    }

    private static func four(_ header: [UInt8], _ place: Int64) -> Block? {
        guard header.count >= common4 else { return nil }
        let (kind, flags) = (UInt64(header[2]), number(header[3..<5]))
        let fields = header[common4...]
        var data = flags & hasData4 != 0 ? number(fields.prefix(4)) : 0
        if kind == file4, flags & isLarge4 != 0 {
            guard header.count >= highSize4.upperBound else { return nil }
            data |= number(header[highSize4]) << 32
        }
        return Block(kind: kind, flags: flags, fields: fields, next: sum(place, number(header[5..<7]), data))
    }

    private static func five(_ header: [UInt8], _ place: Int64) -> Block? {
        var rest = header.dropFirst(4)
        guard let size = variableNumber(&rest) else { return nil }
        let start = UInt64(header.count - rest.count)
        guard let kind = variableNumber(&rest), let flags = variableNumber(&rest) else { return nil }
        if flags & hasExtra5 != 0, variableNumber(&rest) == nil { return nil }
        guard let data = flags & hasData5 != 0 ? variableNumber(&rest) : 0 else { return nil }
        return Block(kind: kind, flags: flags, fields: rest, next: sum(sum(place, start, size), data, 0))
    }

    /// Seven bits a byte, the lowest first; the top bit says that more follow.
    static func variableNumber(_ bytes: inout ArraySlice<UInt8>) -> UInt64? {
        var value: UInt64 = 0
        for shift in stride(from: 0, to: UInt64.bitWidth, by: 7) {
            guard let byte = bytes.popFirst() else { return nil }
            value |= UInt64(byte & 0x7F) << UInt64(shift)
            if byte & 0x80 == 0 { return value }
        }
        return nil
    }

    static func number(_ bytes: ArraySlice<UInt8>) -> UInt64 {
        bytes.reversed().reduce(0) { $0 << 8 | UInt64($1) }
    }

    /// Saturates: a place past the end of any file holds no block.
    private static func sum(_ place: Int64, _ first: UInt64, _ second: UInt64) -> Int64 {
        let (sizes, tooLarge) = first.addingReportingOverflow(second)
        let (sum, overflow) = place.addingReportingOverflow(Int64(clamping: sizes))
        return tooLarge || overflow ? .max : sum
    }

    /// Fewer when the file ends first.
    static func bytes(_ file: Int32, _ place: Int64, _ count: Int) -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: count)
        let found = pread(file, &buffer, count, off_t(place))
        return Array(buffer.prefix(max(0, found)))
    }
}
