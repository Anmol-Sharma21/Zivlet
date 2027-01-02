/// The one key of a Standard file from its password ([MS-OFFCRYPTO] 2.3.4.7).
enum StandardPasswordKey {
    static let rounds = 50_000
    private static let blockBytes = 64

    /// `password` is UTF-16 little-endian without a terminator.
    static func derive(
        password: SecureBytes, salt: [UInt8], keyBytes: Int, isCancelled: () -> Bool
    ) throws(OfficeCryptoError) -> SecureBytes {
        let spun = try SpinHash.run(
            password: password, salt: salt, hash: .sha1, rounds: rounds, isCancelled: isCancelled)
        let block: UInt32 = 0
        let final = OfficeHash.sha1.digest(spun, then: [UInt8](littleEndian: block))
        let (inner, outer) = (half(final, fill: 0x36), half(final, fill: 0x5C))

        let both = SecureBytes(count: inner.count + outer.count)
        both.withMutableBytes { target in
            inner.withBytes { target.copyMemory(from: $0) }
            outer.withBytes { UnsafeMutableRawBufferPointer(rebasing: target[inner.count...]).copyMemory(from: $0) }
        }
        return both.resized(to: keyBytes)
    }

    /// The hash of a block of `fill` with `digest` mixed into its start.
    private static func half(_ digest: SecureBytes, fill: UInt8) -> SecureBytes {
        let block = digest.resized(to: blockBytes)
        block.withMutableBytes { bytes in
            for place in bytes.indices { bytes[place] ^= fill }
        }
        return OfficeHash.sha1.digest(block)
    }
}
