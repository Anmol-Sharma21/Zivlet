import Foundation
import OfficeTestSupport
import TestSupport
import Testing

@testable import EngineOfficeCrypto

/// Keeps what it is given, and the sizes of the writes.
final class MemorySink: LargeStreamSink {
    private(set) var bytes = Data()
    private(set) var largestWrite = 0
    func write(_ piece: UnsafeRawBufferPointer) {
        bytes.append(contentsOf: piece)
        largestWrite = max(largestWrite, piece.count)
    }
}

/// A stream in memory that counts the bytes read from all its copies.
struct SpyStream: PackageStream {
    final class Counter { var bytes = 0 }

    let data: Data
    let counter = Counter()
    private var position = 0

    init(_ data: Data) { self.data = data }

    var length: Int { data.count }

    mutating func move(to offset: Int) { position = offset }

    mutating func read(into buffer: UnsafeMutableRawBufferPointer) -> Int {
        let count = min(buffer.count, data.count - position)
        data.copyBytes(to: buffer, from: position..<(position + count))
        position += count
        counter.bytes += count
        return count
    }
}

/// A password no one knows beforehand, as the UTF-16 bytes Office hashes.
func randomPassword() -> SecureBytes {
    let text = "पास" + UUID().uuidString
    return SecureBytes(text.utf16.flatMap { [UInt8](littleEndian: $0) })
}

/// Locks and unlocks in memory, without a container.
enum Agile {
    static let fast = AgileEncryptor.Parameters(hash: .sha512, keyBits: 256, spinCount: 1_000)

    static func lock(
        _ package: Data, _ password: SecureBytes, _ parameters: AgileEncryptor.Parameters = .product
    ) throws -> (descriptor: AgileDescriptor, stream: Data, largestWrite: Int) {
        let sink = MemorySink()
        let descriptor = try AgileEncryptor.encrypt(
            MappedInput(bytes: package), password: password, parameters: parameters, into: sink,
            isCancelled: { false })
        return (descriptor, sink.bytes, sink.largestWrite)
    }

    static func unlock(_ stream: Data, _ descriptor: AgileDescriptor, _ password: SecureBytes) throws -> Data {
        let sink = MemorySink()
        let decryptor = try AgileDecryptor(descriptor, password: password, isCancelled: { false })
        let checked = try decryptor.checkIntegrity(SpyStream(stream), isCancelled: { false })
        try decryptor.decrypt(checked, into: sink, isCancelled: { false })
        return sink.bytes
    }
}

@Suite("Agile round trips")
struct AgileRoundTripTests {
    @Test(arguments: [OOXMLFixtures.Size.tiny, .small, .large])
    func theSamePackageComesBack(_ size: OOXMLFixtures.Size) throws {
        let package = OOXMLFixtures.docx.package(size)
        let password = randomPassword()
        let locked = try Agile.lock(package, password)
        #expect(locked.stream.count == 8 + package.count.rounded(upTo: 16))
        #expect(locked.largestWrite <= 4_096)
        #expect(try Agile.unlock(locked.stream, locked.descriptor, password) == package)
    }

    /// Lengths around a block and a segment.
    @Test(arguments: [0, 1, 15, 16, 17, 4_095, 4_096, 4_097, 8_192])
    func everyLengthComesBack(_ count: Int) throws {
        let package = Data(random(count))
        let password = randomPassword()
        let locked = try Agile.lock(package, password, Agile.fast)
        #expect(try Agile.unlock(locked.stream, locked.descriptor, password) == package)
    }

    @Test func everyKindOfPackageComesBack() throws {
        for kind in OOXMLFixtures.allCases {
            let package = kind.package()
            let password = randomPassword()
            let locked = try Agile.lock(package, password, Agile.fast)
            #expect(try Agile.unlock(locked.stream, locked.descriptor, password) == package)
        }
    }

    @Test func twoLocksOfOneFileShareNothing() throws {
        let package = OOXMLFixtures.xlsx.package()
        let password = randomPassword()
        let (one, two) = (try Agile.lock(package, password, Agile.fast), try Agile.lock(package, password, Agile.fast))
        #expect(one.descriptor.keyData.salt != two.descriptor.keyData.salt)
        #expect(one.descriptor.password.parameters.salt != two.descriptor.password.parameters.salt)
        #expect(one.descriptor.password.encryptedVerifierInput != two.descriptor.password.encryptedVerifierInput)
        #expect(one.descriptor.password.encryptedPackageKey != two.descriptor.password.encryptedPackageKey)
        #expect(one.descriptor.integrity != two.descriptor.integrity)
        #expect(one.stream.dropFirst(8).prefix(64) != two.stream.dropFirst(8).prefix(64))
        #expect(try Agile.unlock(one.stream, one.descriptor, password) == package)
        #expect(try Agile.unlock(two.stream, two.descriptor, password) == package)
    }

    /// What the product writes has one strength.
    @Test func theProductLocksWithAES256AndSHA512() throws {
        let descriptor = try Agile.lock(Data(random(100)), randomPassword()).descriptor
        for parameters in [descriptor.keyData, descriptor.password.parameters] {
            #expect(parameters.keyBits == 256 && parameters.hash == .sha512 && parameters.salt.count == 16)
        }
        #expect(descriptor.password.spinCount == 100_000)
    }

    /// Office 2010 wrote AES-128 with SHA-1.
    @Test(arguments: [(OfficeHash.sha1, 128), (.sha256, 192), (.sha384, 256)])
    func weakerFilesAreRead(_ hash: OfficeHash, _ keyBits: Int) throws {
        let package = OOXMLFixtures.pptx.package()
        let password = randomPassword()
        let parameters = AgileEncryptor.Parameters(hash: hash, keyBits: keyBits, spinCount: 1_000)
        let locked = try Agile.lock(package, password, parameters)
        #expect(locked.descriptor.keyData.hash == hash)
        #expect(try Agile.unlock(locked.stream, locked.descriptor, password) == package)
    }

    @Test func aFileIsReadThroughItsMapping() throws {
        let dir = try TempDir()
        let url = try dir.file("Report.docx", "contents")
        #expect(try MappedInput(mapping: url).count == 8)
        #expect(throws: OfficeCryptoError.container(.unreadable)) { try MappedInput(mapping: dir.url) }
    }

    @Test func aPackageOverTheLimitIsRefused() throws {
        let dir = try TempDir()
        let url = try dir.file("sparse.docx")
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(OfficeLimits.packageBytes + 1))
        #expect(throws: OfficeCryptoError.tooLarge) { try MappedInput(mapping: url) }
    }
}
