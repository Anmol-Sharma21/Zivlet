/// The limits on an Office file Zivlet will touch, so a hostile file costs a refusal, not the worker.
enum OfficeLimits {
    /// 128 MB as Finder counts it: the largest package Zivlet locks or unlocks.
    static let packageBytes = 128_000_000
    /// The package, its encryption data and the container's tables.
    static let containerBytes = 130_000_000
    static let directoryEntries = 1_024
    /// The most an `EncryptionInfo` stream, or any stream read whole, may hold.
    static let descriptorBytes = 65_536
    /// The most rounds of password hashing a file may ask for: [MS-OFFCRYPTO]'s own maximum.
    static let maximumSpins = 10_000_000
    static let saltBytes = 1...64
    /// The largest `EncryptedPackage` stream that goes into a version 3 container. Set it to `Int.max` if
    /// Office turns out to refuse version 4.
    static let v3StreamLimit = 6_000_000
}
