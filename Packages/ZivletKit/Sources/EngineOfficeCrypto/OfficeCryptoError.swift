/// Why an Office file could not be locked or unlocked. No case carries a byte of the file, a key or a password.
enum OfficeCryptoError: Error, Equatable, Sendable {
    case cancelled
    case wrongPassword
    /// The password is right, but the package is not the one that was locked.
    case integrityFailed
    /// An encryption Zivlet does not read: another cipher, hash or chaining, RC4, Extensible, or too many rounds.
    case unsupported
    /// Only a certificate opens the file, no password.
    case certificateOnly
    /// The encryption data, or the package inside, breaks the format's rules.
    case damaged
    /// The package is over `OfficeLimits.packageBytes`.
    case tooLarge
    /// The compound file around it was refused, or could not be read or written.
    case container(CFBError)
    /// Bytes to encrypt or decrypt that are not a whole number of 16-byte blocks.
    case notWholeBlocks
    /// A key or initialisation vector of a size AES does not take, or a failure inside CommonCrypto.
    case cipher
    /// The system gave no random bytes.
    case noRandomBytes
}
