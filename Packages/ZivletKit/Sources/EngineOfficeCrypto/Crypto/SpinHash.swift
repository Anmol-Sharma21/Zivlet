/// The slow hash both encryptions begin with ([MS-OFFCRYPTO] 2.3.4.7, 2.3.4.11): `H0 = H(salt ‖ password)`, then
/// `Hn = H(n ‖ Hn−1)` for as many rounds as the file asks for, the round's number in four little-endian bytes.
enum SpinHash {
    /// How many rounds run between two looks at the cancel flag.
    static let roundsPerCheck = 10_000

    /// Told the rounds done so far at every look at the flag, for tests that count instead of using a clock.
    @TaskLocal static var observer: (@Sendable (Int) -> Void)?

    static func run(
        password: SecureBytes, salt: [UInt8], hash: OfficeHash, rounds: Int, isCancelled: () -> Bool
    ) throws(OfficeCryptoError) -> SecureBytes {
        let start = SecureBytes(count: salt.count + password.count)
        start.withMutableBytes { target in
            target.copyBytes(from: salt)
            password.withBytes { UnsafeMutableRawBufferPointer(rebasing: target[salt.count...]).copyMemory(from: $0) }
        }
        defer { start.wipe() }

        let digest = hash.digest(start)
        let message = SecureBytes(count: 4 + hash.byteCount)
        defer { message.wipe() }
        var done = 0
        while true {
            observer?(done)
            guard !isCancelled() else { throw .cancelled }
            guard done < rounds else { return digest }
            let end = min(rounds, done + roundsPerCheck)
            spin(done..<end, hash: hash, digest: digest, message: message)
            done = end
        }
    }

    /// Rounds without a stop. `message` is the round's number and the last digest, side by side.
    private static func spin(_ rounds: Range<Int>, hash: OfficeHash, digest: SecureBytes, message: SecureBytes) {
        digest.withMutableBytes { digestBytes in
            message.withMutableBytes { messageBytes in
                guard let target = digestBytes.assumingMemoryBound(to: UInt8.self).baseAddress else { return }
                let last = UnsafeMutableRawBufferPointer(rebasing: messageBytes[4...])
                for round in rounds {
                    messageBytes.storeBytes(of: UInt32(round).littleEndian, as: UInt32.self)
                    last.copyMemory(from: UnsafeRawBufferPointer(digestBytes))
                    hash.digest(UnsafeRawBufferPointer(messageBytes), into: target)
                }
            }
        }
    }
}
