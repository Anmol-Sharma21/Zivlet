import Foundation
import OfficeTestSupport
import TestSupport
import Testing

@testable import EngineOfficeCrypto

/// The check that stands in for the HMAC Office 2007 files lack: a whole ZIP, every part as its checksum says.
@Suite("Package check")
struct PackageCheckTests {
    private static let types = ("[Content_Types].xml", Data("<Types/>".utf8))
    private static let text = Data(String(repeating: "Lock this file. ", count: 9_000).utf8)

    private func check(_ package: Data) throws { try PackageCheck.check(FileBytes(package), isCancelled: { false }) }

    private func expectRefusal(_ package: Data, _ comment: Comment) {
        #expect(throws: OfficeCryptoError.integrityFailed, comment) { try check(package) }
    }

    private static func sample(deflated: Bool) -> Data {
        StoredZip.archive(
            [types, ("word/document.xml", text), ("empty.bin", Data()), ("blob.bin", Data(random(70_000)))],
            deflated: deflated)
    }

    @Test(arguments: [true, false])
    func aSoundPackagePasses(_ deflated: Bool) throws {
        let package = Self.sample(deflated: deflated)
        #expect(deflated == (package.count < 100_000))
        try check(package)
        for kind in OOXMLFixtures.allCases { try check(kind.package()) }
    }

    /// Writers that do not know a part's size beforehand, or that write every size as ZIP64, in the local headers.
    @Test(arguments: StoredZip.LocalHeaders.allCases, [true, false])
    func everyKindOfLocalHeaderPasses(_ local: StoredZip.LocalHeaders, _ deflated: Bool) throws {
        let parts = [Self.types, ("word/document.xml", Self.text), ("empty.bin", Data())]
        let package = StoredZip.archive(parts, deflated: deflated, local: local)
        try check(package)
        let place = package.count / 3
        var changed = package
        changed[place] ^= 0x10
        expectRefusal(changed, "byte \(place)")
    }

    /// The sizes in a ZIP64 extra field are held to the directory's too.
    @Test func aZIP64HeaderThatLiesIsRefused() throws {
        let package = StoredZip.archive([Self.types, ("a.xml", Self.text)], local: .zip64)
        let extra = 30 + Self.types.0.utf8.count
        for (place, name) in [
            (28, "length"), (extra, "id"), (extra + 2, "size"), (extra + 4, "whole"), (extra + 12, "stored"),
        ] {
            var changed = package
            changed[place] ^= 1
            expectRefusal(changed, "\(name)")
        }
    }

    /// The system's own `zip` writes its parts another way: extra fields, and deflate by another coder.
    @Test func aPackageOfTheSystemsZipPasses() throws {
        let dir = try TempDir()
        try dir.file("[Content_Types].xml", "<Types/>")
        try Self.text.write(to: dir.url.appending(path: "document.xml"))
        let tool = Process()
        tool.executableURL = URL(filePath: "/usr/bin/zip")
        tool.arguments = ["-q", "-r", "made.zip", "."]
        tool.currentDirectoryURL = dir.url
        try tool.run()
        tool.waitUntilExit()
        try check(Data(contentsOf: dir.url.appending(path: "made.zip")))
    }

    @Test(arguments: [true, false])
    func aChangedPartIsRefused(_ deflated: Bool) throws {
        let package = Self.sample(deflated: deflated)
        let first = 30 + Self.types.0.utf8.count
        for place in [first + 2, first + 400, package.count / 2, package.count - 400] {
            var changed = package
            changed[place] ^= 0x10
            expectRefusal(changed, "byte \(place)")
        }
    }

    @Test func everyCutIsRefused() {
        let package = OOXMLFixtures.docx.package()
        for length in 0..<package.count { expectRefusal(package.prefix(length), "\(length) bytes") }
        expectRefusal(package + Data([0]), "a byte after the end")
    }

    @Test func aZipThatIsNoOfficePackageIsRefused() {
        expectRefusal(StoredZip.archive([("notes.txt", Self.text)]), "no content types")
        expectRefusal(StoredZip.archive([]), "no parts")
    }

    /// A directory that claims another size, method, flag or place than the part has.
    @Test(arguments: [true, false])
    func aDirectoryThatLiesIsRefused(_ deflated: Bool) throws {
        let package = Self.sample(deflated: deflated)
        let directory = try #require(package.firstRange(of: Data([0x50, 0x4B, 1, 2]))).lowerBound
        for (field, name) in [
            (8, "encrypted"), (10, "method"), (16, "checksum"), (20, "stored"), (24, "size"), (42, "place"),
        ] {
            var changed = package
            changed[directory + field] ^= 1
            expectRefusal(changed, "\(name)")
        }
        for field in [20, 24, 42] {
            var changed = package
            changed.replaceSubrange((directory + field)..<(directory + field + 4), with: [0xFF, 0xFF, 0xFF, 0xFF])
            expectRefusal(changed, "field \(field) at its largest")
        }
    }

    /// Two entries for one part's bytes: how a small file can claim to unpack without end.
    @Test func partsThatShareTheirBytesAreRefused() throws {
        let package = StoredZip.archive([Self.types, ("blob.bin", Data(random(5_000)))])
        let directory = try #require(package.firstRange(of: Data([0x50, 0x4B, 1, 2]))).lowerBound
        let end = package.count - 22
        var record = package[end...]
        let entries = package[directory..<end]
        let twice = entries + entries
        record.replaceSubrange((end + 8)..<(end + 16), with: [4, 0, 4, 0] + [UInt8](littleEndian: UInt32(twice.count)))
        expectRefusal(package[..<directory] + twice + record, "shared")
    }

    @Test func aCancelStopsIt() {
        #expect(throws: OfficeCryptoError.cancelled) {
            try PackageCheck.check(FileBytes(OOXMLFixtures.docx.package()), isCancelled: { true })
        }
    }
}
