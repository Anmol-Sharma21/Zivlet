/// Little-endian integers in byte arrays, as compound files and the Office structures store them.
extension Array where Element == UInt8 {
    /// The integer at `offset`, or nil when the array ends before it does.
    func littleEndian<Value: FixedWidthInteger & UnsignedInteger>(
        _ type: Value.Type = Value.self, at offset: Int
    ) -> Value? {
        let size = MemoryLayout<Value>.size
        guard offset >= 0, count >= size, offset <= count - size else { return nil }
        return (0..<size).reduce(Value(0)) { $0 | Value(self[offset + $1]) << Value($1 * 8) }
    }

    init<Value: FixedWidthInteger & UnsignedInteger>(littleEndian value: Value) {
        self = (0..<MemoryLayout<Value>.size).map { UInt8(truncatingIfNeeded: value >> Value($0 * 8)) }
    }

    /// The same bytes with zeros after them, up to `length`.
    func padded(to length: Int) -> [UInt8] {
        self + [UInt8](repeating: 0, count: Swift.max(0, length - count))
    }
}

extension Int {
    /// How many blocks of `size` hold this many.
    func blocks(of size: Int) -> Int { self / size + (self % size == 0 ? 0 : 1) }

    /// This many, rounded up to a multiple of `size`.
    func rounded(upTo size: Int) -> Int { blocks(of: size) * size }
}
