import Foundation

extension FuzzTarget {
    /// A sound container to start mutations from.
    public struct Seed: Sendable {
        public let name: String
        public let bytes: [UInt8]
        /// The size of the package of zeros inside.
        let packageBytes: Int
    }

    /// Four locked files of zeros, one for each way a container is laid out: the package in the mini stream, in
    /// version 3, in version 4, and in a version 3 file large enough to need a DIFAT sector. Their password is the
    /// empty one, which the target tries.
    public static func seeds() throws -> [Seed] {
        try [
            seed("tiny", packageBytes: 1_200, .v3), seed("small-v3", packageBytes: 160_000, .v3),
            seed("small-v4", packageBytes: 160_000, .v4), seed("difat-v3", packageBytes: 7_500_000, .v3),
        ]
    }

    private static func seed(
        _ name: String, packageBytes: Int, _ version: CFBVersion
    ) throws(OfficeCryptoError) -> Seed {
        let output = MemoryOutput()
        // One round: no one guesses at this password.
        let parameters = AgileEncryptor.Parameters(hash: .sha512, keyBits: 256, spinCount: 1)
        try EncryptedPackageWriter.write(
            MappedInput(bytes: Data(count: packageBytes)), password: SecureBytes(passwordText), to: output,
            version: version,
            parameters: parameters, isCancelled: { false })
        return Seed(name: name, bytes: output.bytes, packageBytes: packageBytes)
    }
}

/// Keeps a container in memory.
private final class MemoryOutput: CFBOutput {
    private(set) var bytes: [UInt8] = []

    func write(_ piece: UnsafeRawBufferPointer, at offset: Int) {
        let end = offset + piece.count
        if end > bytes.count { bytes += [UInt8](repeating: 0, count: end - bytes.count) }
        bytes.replaceSubrange(offset..<end, with: piece)
    }
}
