import Foundation

/// What `lz4 -l` writes: blocks one after the other, and nothing that says how many.
public enum LegacyLZ4 {
    private static let magic = 0x184C_2102

    public static func file(_ blocks: [Data]) -> Data {
        var file = Data()
        file.u32(magic)
        for block in blocks {
            let packed = literals(block)
            file.u32(packed.count)
            file.append(packed)
        }
        return file
    }

    /// A block of literals only: a token, the rest of the length in steps of 255, and the bytes.
    private static func literals(_ data: Data) -> Data {
        let rest = data.count - 15
        precondition(rest >= 0)
        return [0xF0] + Data(repeating: 255, count: rest / 255) + [UInt8(rest % 255)] + data
    }
}
