import Foundation
import OfficeTestSupport
import Synchronization
import TestSupport
import Testing

@testable import EngineOfficeCrypto

/// What a file is, without a password and without the slow hash.
@Suite("Office probe")
struct OfficeProbeTests {
    let dir: TempDir

    init() throws { dir = try TempDir() }

    private func classify(info: [UInt8]?, dataSpaces: CFBNode? = nil, package: Int? = 64) throws -> OfficeProbe.Result {
        OfficeProbe.classify(try TestContainer.made(info: info, dataSpaces: dataSpaces, package: package, in: dir))
    }

    private func classify(_ bytes: Data) throws -> OfficeProbe.Result {
        let url = dir.url.appending(path: "Some.docx")
        try bytes.write(to: url)
        return OfficeProbe.classify(url)
    }

    private static func info(spins: Int = 1_000) -> [UInt8] {
        EncryptionInfoReader.agileStream(AgileDescriptorTests.descriptor(spins: spins))
    }

    private static func dataSpaces(map: [UInt8], transform: [UInt8] = DataSpaces.transform) throws -> CFBNode {
        try DataSpaces.storage(map: map, transform: transform)
    }

    @Test func aPlainPackage() throws {
        for kind in OOXMLFixtures.allCases { #expect(try classify(kind.package()) == .plain) }
    }

    @Test func aFileWeLocked() throws {
        let url = try TestContainer.locked(OOXMLFixtures.docx.package(.small), randomPassword(), in: dir)
        #expect(OfficeProbe.classify(url) == .agile)
    }

    /// A synthetic rights-managed file: no real one was at hand.
    @Test func aRightsManagedFile() throws {
        let map = DataSpaces.map(of: ["DRMEncryptedDataSpace"])
        #expect(try classify(info: nil, dataSpaces: Self.dataSpaces(map: map)) == .irm)
        #expect(try classify(info: Self.info(), dataSpaces: Self.dataSpaces(map: map)) == .irm)
        #expect(try classify(info: nil) == .irm)
    }

    @Test func anotherTransformIsRightsManagement() throws {
        let transform = DataSpaces.transform(named: "Microsoft.Metadata.DRMTransform")
        let node = try Self.dataSpaces(map: DataSpaces.map, transform: transform)
        #expect(try classify(info: Self.info(), dataSpaces: node) == .irm)
    }

    /// Other writers leave the data spaces out; the package still opens without them.
    @Test func aFileWithoutDataSpaces() throws {
        #expect(try classify(info: Self.info()) == .agile)
    }

    @Test func anExtensibleOrCertificateFileIsUnsupported() throws {
        #expect(try classify(info: [4, 0, 3, 0, 0x10, 0, 0, 0]) == .unsupported)
        let xml = AgileDescriptorTests.xml().replacing("<p:encryptedKey ", with: "<c:encryptedKey ")
        #expect(try classify(info: AgileDescriptorTests.stream(xml)) == .unsupported)
    }

    @Test func anOldWordFileIsNoEncryptedPackage() throws {
        let url = try TestContainer.write("Old.doc", in: dir) { output in
            try CFBWriter(output: output, version: .v3).finish(root: [.stream(try CFBName("WordDocument"), [1, 2, 3])])
        }
        #expect(OfficeProbe.classify(url) == .notEncryptedPackage)
    }

    @Test func otherBytesAreNoEncryptedPackage() throws {
        #expect(try classify(Data([1] + random(5_000))) == .notEncryptedPackage)
        #expect(try classify(Data()) == .notEncryptedPackage)
        #expect(try classify(Data("PK\u{3}".utf8)) == .notEncryptedPackage)
    }

    @Test func brokenFilesAreDamaged() throws {
        #expect(try classify(HostileCFB.file(.directoryLoop)) == .damaged)
        #expect(try classify(info: [4, 0]) == .damaged)
        #expect(try classify(info: Self.info(), package: nil) == .damaged)
        #expect(try classify(info: Self.info(), dataSpaces: Self.dataSpaces(map: [1, 2, 3])) == .damaged)
    }

    @Test func aFileThatIsNotThereIsUnreadable() {
        #expect(OfficeProbe.classify(dir.url.appending(path: "none")) == .unreadable)
    }

    @Test func aPackageOverTheLimitIsTooLarge() throws {
        let url = try dir.file("Large.docx", "PK\u{3}\u{4}")
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        for size in [OfficeLimits.packageBytes + 1, OfficeLimits.containerBytes + 1] {
            try handle.seek(toOffset: UInt64(size - 1))
            try handle.write(contentsOf: Data([0]))
            #expect(OfficeProbe.classify(url) == .tooLarge)
        }
    }

    /// A hostile count costs nothing here: no round is run.
    @Test func theMostRoundsAreClassifiedWithoutTheSlowHash() throws {
        let looks = Mutex(0)
        let result = try SpinHash.$observer.withValue({ _ in looks.withLock { $0 += 1 } }) {
            try classify(info: Self.info(spins: OfficeLimits.maximumSpins))
        }
        #expect(result == .agile && looks.withLock { $0 } == 0)
    }
}
