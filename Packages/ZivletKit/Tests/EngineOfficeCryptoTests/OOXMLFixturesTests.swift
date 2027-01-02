import Foundation
import OfficeTestSupport
import TestSupport
import Testing

/// The packages the other suites lock are sound ZIP files, in the order Office writes them.
@Suite("Office test packages")
struct OOXMLFixturesTests {
    /// What `unzip -t` ends with, or nil when the tool is absent.
    static func unzipTest(_ url: URL) throws -> Int32? {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/unzip") else { return nil }
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/unzip")
        process.arguments = ["-tqq", url.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    @Test(arguments: OOXMLFixtures.allCases)
    func everyPackageIsASoundZip(_ kind: OOXMLFixtures) throws {
        let dir = try TempDir()
        for (size, range) in [(OOXMLFixtures.Size.tiny, 500..<4_088), (.small, 160_000..<170_000)] {
            let package = kind.package(size)
            #expect(range.contains(package.count), "\(package.count)")
            #expect(package.starts(with: [0x50, 0x4B, 3, 4]))
            #expect(package[30...].starts(with: Data("[Content_Types].xml".utf8)))
            let url = dir.url.appending(path: "\(size).\(kind)")
            try package.write(to: url)
            if let status = try Self.unzipTest(url) { #expect(status == 0) }
        }
    }

    /// The check value of CRC-32 and a wrong one noticed by `unzip`.
    @Test func theChecksumIsCRC32() throws {
        #expect(StoredZip.crc32(Data("123456789".utf8)) == 0xCBF4_3926)
        let dir = try TempDir()
        var package = [UInt8](OOXMLFixtures.docx.package())
        package[60] ^= 1
        let url = dir.url.appending(path: "broken.zip")
        try Data(package).write(to: url)
        if let status = try Self.unzipTest(url) { #expect(status != 0) }
    }
}
