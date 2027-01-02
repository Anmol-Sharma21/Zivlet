/// Whether a file looks locked, from its first and last bytes. Only a hint for a label before the drop: the
/// job itself opens the file with its engine and decides. Anything unusual is `.unknown`, never a guess.
public enum EncryptionHint: Sendable, Equatable {
    case plain, encrypted, unknown

    /// How many bytes of each end `read` needs.
    public struct Window: Sendable, Equatable {
        public let head: Int
        public let tail: Int
    }

    /// The most that is read of one file before the drop.
    public static let byteBudget = 65_536

    /// Nil for a format that cannot be locked here.
    public static func window(for format: FormatID) -> Window? {
        switch format {
        case .pdf: Window(head: 0, tail: byteBudget)
        case .zip: Window(head: ZIPHint.localHeaderSize, tail: byteBudget - ZIPHint.localHeaderSize)
        case .docx, .xlsx, .pptx: Window(head: OfficeHint.compoundFile.count, tail: 0)
        default: nil
        }
    }

    /// `head` and `tail` are the file's ends as `window(for:)` asks; they overlap in a small file. `size` is the
    /// whole file's.
    public static func read(_ format: FormatID, head: [UInt8], tail: [UInt8], size: Int64) -> EncryptionHint {
        switch format {
        case .pdf: PDFHint.read(tail: tail, size: size)
        case .zip: ZIPHint.read(head: head, tail: tail)
        case .docx, .xlsx, .pptx: OfficeHint.read(head: head)
        default: .unknown
        }
    }
}

/// An Office file with a password is a compound file that holds the encrypted ZIP (MS-OFFCRYPTO 2.3).
private enum OfficeHint {
    static let compoundFile: [UInt8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]

    static func read(head: [UInt8]) -> EncryptionHint {
        if head.starts(with: compoundFile) { return .encrypted }
        return head.starts(with: ZIPHint.localHeader) ? .plain : .unknown
    }
}

/// Bit 0 of an entry's flags says that it is encrypted (APPNOTE 4.4.4).
private enum ZIPHint {
    static let localHeader: [UInt8] = [0x50, 0x4B, 3, 4]
    static let localHeaderSize = 30
    private static let centralHeader: [UInt8] = [0x50, 0x4B, 1, 2]
    private static let centralHeaderSize = 46
    private static let endRecord: [UInt8] = [0x50, 0x4B, 5, 6]
    private static let endRecordSize = 22
    /// Values that say the real ones are in a ZIP64 record.
    private static let zip64Count = 0xFFFF
    private static let zip64Size = 0xFFFF_FFFF

    static func read(head: [UInt8], tail: [UInt8]) -> EncryptionHint {
        if head.starts(with: localHeader), isEncrypted(head, flagsAt: 6) { return .encrypted }
        guard let end = lastEndRecord(in: tail), let count = tail.number(at: end + 10, bytes: 2),
            let size = tail.number(at: end + 12, bytes: 4), count != zip64Count, size != zip64Size, size <= end
        else { return .unknown }
        return readList(tail, from: end - size, to: end, count: count)
    }

    /// The end record is the last thing in the file but for its own comment, which may hold the same four bytes.
    private static func lastEndRecord(in tail: [UInt8]) -> Int? {
        guard tail.count >= endRecordSize else { return nil }
        return stride(from: tail.count - endRecordSize, through: 0, by: -1).first { start in
            tail[start] == endRecord[0] && tail[start...].starts(with: endRecord)
                && tail.number(at: start + 20, bytes: 2) == tail.count - start - endRecordSize
        }
    }

    private static func readList(_ tail: [UInt8], from start: Int, to end: Int, count: Int) -> EncryptionHint {
        var next = start
        for _ in 0..<count {
            guard next + centralHeaderSize <= end, tail[next...].starts(with: centralHeader),
                let name = tail.number(at: next + 28, bytes: 2), let extra = tail.number(at: next + 30, bytes: 2),
                let comment = tail.number(at: next + 32, bytes: 2)
            else { return .unknown }
            if isEncrypted(tail, flagsAt: next + 8) { return .encrypted }
            next += centralHeaderSize + name + extra + comment
        }
        return next == end ? .plain : .unknown
    }

    private static func isEncrypted(_ bytes: [UInt8], flagsAt offset: Int) -> Bool {
        bytes.number(at: offset, bytes: 2).map { $0 & 1 == 1 } ?? false
    }
}

/// A locked PDF names its `/Encrypt` dictionary in the trailer that `startxref` points to (ISO 32000-2, 7.6.1).
private enum PDFHint {
    private static let pointer = Array("startxref".utf8)
    private static let key = Array("/Encrypt".utf8)
    private static let maxDigits = 18

    static func read(tail: [UInt8], size: Int64) -> EncryptionHint {
        guard let pointerStart = tail.lastIndex(of: pointer),
            let offset = number(in: tail[(pointerStart + pointer.count)...])
        else { return .unknown }
        let start = offset - (size - Int64(tail.count))
        guard start >= 0, start < Int64(pointerStart),
            let trailer = trailer(in: tail[Int(start)..<pointerStart])
        else { return .unknown }
        return namesEncryption(trailer) ? .encrypted : .plain
    }

    /// The dictionary after a classic table, or the one that starts a cross-reference stream.
    private static func trailer(in section: ArraySlice<UInt8>) -> ArraySlice<UInt8>? {
        let body = section.drop(while: isSpace)
        if body.starts(with: Array("xref".utf8)) {
            return body.firstIndex(of: Array("trailer".utf8)).map { body[$0...] }
        }
        guard let first = body.first, isDigit(first) else { return nil }
        return body.firstIndex(of: Array("stream".utf8)).map { body[..<$0] }
    }

    /// `/EncryptMetadata` is another name.
    private static func namesEncryption(_ trailer: ArraySlice<UInt8>) -> Bool {
        var rest = trailer
        while let found = rest.firstIndex(of: key) {
            rest = rest[(found + key.count)...]
            guard let next = rest.first, isRegular(next) else { return true }
        }
        return false
    }

    private static func number(in bytes: ArraySlice<UInt8>) -> Int64? {
        let digits = bytes.drop(while: isSpace).prefix(while: isDigit)
        guard (1...maxDigits).contains(digits.count) else { return nil }
        return Int64(String(decoding: digits, as: UTF8.self))
    }

    private static func isDigit(_ byte: UInt8) -> Bool { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) }
    private static func isSpace(_ byte: UInt8) -> Bool { [0, 9, 10, 12, 13, 32].contains(byte) }
    private static func isRegular(_ byte: UInt8) -> Bool { !isSpace(byte) && !Array("()<>[]{}/%".utf8).contains(byte) }
}

extension [UInt8] {
    /// A little-endian number, nil when it does not fit in the array.
    fileprivate func number(at offset: Int, bytes: Int) -> Int? {
        guard offset >= 0, offset + bytes <= count else { return nil }
        return self[offset..<(offset + bytes)].reversed().reduce(0) { $0 << 8 | Int($1) }
    }

    fileprivate func lastIndex(of word: [UInt8]) -> Int? {
        guard count >= word.count else { return nil }
        return stride(from: count - word.count, through: 0, by: -1).first {
            self[$0] == word[0] && self[$0...].starts(with: word)
        }
    }
}

extension ArraySlice<UInt8> {
    fileprivate func firstIndex(of word: [UInt8]) -> Int? {
        indices.first { self[$0] == word[0] && self[$0...].starts(with: word) }
    }
}
