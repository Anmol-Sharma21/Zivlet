/// The cipher settings that an Agile file gives twice, for the package and for the password's own keys
/// ([MS-OFFCRYPTO] 2.3.4.10). The cipher itself is always AES in CBC mode here; the reader refuses any other.
struct AgileParameters: Equatable, Sendable {
    let salt: [UInt8]
    let keyBits: Int
    let hash: OfficeHash

    var keyBytes: Int { keyBits / 8 }
}

/// The package's HMAC and the key it was made with, both encrypted with the package key.
struct AgileIntegrity: Equatable, Sendable {
    let encryptedKey: [UInt8]
    let encryptedValue: [UInt8]
}

/// How a password opens the file: the slow hash's settings, a check for the password and the wrapped package key.
struct AgilePasswordEncryptor: Equatable, Sendable {
    let spinCount: Int
    let parameters: AgileParameters
    let encryptedVerifierInput: [UInt8]
    let encryptedVerifierHash: [UInt8]
    let encryptedPackageKey: [UInt8]
}

/// Everything an Agile `EncryptionInfo` stream says. Nothing in it is secret.
struct AgileDescriptor: Equatable, Sendable {
    let keyData: AgileParameters
    let integrity: AgileIntegrity
    let password: AgilePasswordEncryptor
}
