/// What an `EncryptionInfo` stream holds.
enum EncryptionInfo: Equatable, Sendable {
    case agile(AgileDescriptor)
    /// Office 2007's encryption.
    case standard(StandardInfo)
}

/// Reads the `EncryptionInfo` stream: its first four bytes give the version, and the version the kind
/// ([MS-OFFCRYPTO] 2.3.4.5, 2.3.4.6, 2.3.4.10).
enum EncryptionInfoReader {
    /// Version 4.4 and the constant after it.
    private static let agilePrefix: [UInt8] = [4, 0, 4, 0, 0x40, 0, 0, 0]

    static func read(_ bytes: [UInt8]) throws(OfficeCryptoError) -> EncryptionInfo {
        guard bytes.count <= OfficeLimits.descriptorBytes, bytes.count >= agilePrefix.count,
            let major = bytes.littleEndian(UInt16.self, at: 0), let minor = bytes.littleEndian(UInt16.self, at: 2)
        else { throw .damaged }

        switch (major, minor) {
        case (4, 4):
            guard bytes.starts(with: agilePrefix) else { throw .damaged }
            return .agile(try AgileDescriptorXML.decode(Array(bytes.dropFirst(agilePrefix.count))))
        case (2...4, 2):
            return .standard(try StandardInfo(stream: bytes))
        default:
            throw .unsupported
        }
    }

    /// The whole stream for an Agile file.
    static func agileStream(_ descriptor: AgileDescriptor) -> [UInt8] {
        agilePrefix + AgileDescriptorXML.encode(descriptor)
    }
}
