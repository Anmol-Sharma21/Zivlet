import CryptoKit
import Foundation
import Synchronization
import Testing

@testable import EngineOfficeCrypto

/// The Agile key from a password ([MS-OFFCRYPTO] 2.3.4.11), worked out a second time with CryptoKit.
@Suite("Agile password key")
struct AgilePasswordKeyTests {
    static func expected(salt: [UInt8], password: [UInt8], rounds: Int, blockKey: [UInt8]) -> [UInt8] {
        var hash = Array(SHA512.hash(data: salt + password))
        for round in 0..<rounds {
            let number = UInt32(round)
            let prefix = [
                UInt8(number & 255), UInt8(number >> 8 & 255), UInt8(number >> 16 & 255), UInt8(number >> 24),
            ]
            hash = Array(SHA512.hash(data: prefix + hash))
        }
        return Array(SHA512.hash(data: hash + blockKey))
    }

    @Test(arguments: [0, 1, 2, 100_000])
    func cryptoKitGivesTheSameKey(_ rounds: Int) throws {
        let (salt, password) = (random(16), random(24))
        let key = try AgilePasswordKey(
            password: SecureBytes(password), salt: salt, hash: .sha512, rounds: rounds, isCancelled: { false })
        let whole = Self.expected(salt: salt, password: password, rounds: rounds, blockKey: AgileBlockKey.packageKey)
        #expect(key.key(AgileBlockKey.packageKey, bytes: 32).copy() == Array(whole.prefix(32)))
        #expect(key.key(AgileBlockKey.packageKey, bytes: 64).copy() == whole)
    }

    @Test func aShortHashIsPaddedWith0x36() throws {
        let key = try AgilePasswordKey(
            password: SecureBytes(random(8)), salt: random(16), hash: .sha1, rounds: 3, isCancelled: { false })
        let bytes = key.key(AgileBlockKey.verifierInput, bytes: 32).copy()
        #expect(bytes.count == 32 && Array(bytes[20...]) == [UInt8](repeating: 0x36, count: 12))
        #expect(key.key(AgileBlockKey.verifierInput, bytes: 16).copy() == Array(bytes.prefix(16)))
    }

    @Test func anIVIsCutOrPaddedToOneBlock() {
        let salt = random(16)
        let number: [UInt8] = [7, 0, 0, 0]
        #expect(
            AgileIV.make(salt: salt, blockKey: number, hash: .sha512)
                == Array(SHA512.hash(data: salt + number).prefix(16)))
        #expect(AgileIV.make(salt: salt) == salt)
        #expect(AgileIV.make(salt: [1, 2]) == [1, 2] + [UInt8](repeating: 0x36, count: 14))
        #expect(AgileIV.make(salt: salt + [9]) == salt)
    }

    /// No clock: the key tells its observer how many rounds are done each time it looks at the flag.
    @Test func aCancelEndsItWithin10000Rounds() {
        let seen = Mutex<[Int]>([])
        SpinHash.$observer.withValue({ rounds in seen.withLock { $0.append(rounds) } }) {
            #expect(throws: OfficeCryptoError.cancelled) {
                try AgilePasswordKey(
                    password: SecureBytes(random(8)), salt: random(16), hash: .sha512, rounds: 100_000,
                    isCancelled: { true })
            }
        }
        #expect(seen.withLock { $0 } == [0])
    }

    @Test func aCancelHalfwayEndsItAtTheNextLook() {
        let seen = Mutex<[Int]>([])
        SpinHash.$observer.withValue({ rounds in seen.withLock { $0.append(rounds) } }) {
            #expect(throws: OfficeCryptoError.cancelled) {
                try AgilePasswordKey(
                    password: SecureBytes(random(8)), salt: random(16), hash: .sha512, rounds: 100_000,
                    isCancelled: { seen.withLock { $0.last ?? 0 } >= 30_000 })
            }
        }
        #expect(seen.withLock { $0 } == [0, 10_000, 20_000, 30_000])
    }
}
