import Foundation
import OfficeTestSupport
import TestSupport
import Testing

@testable import EngineOfficeCrypto

/// Makes container files for the tests.
enum TestContainer {
    /// An open, empty file for the length of `body`.
    static func write(_ name: String, in dir: TempDir, _ body: (FileOutput) throws -> Void) throws -> URL {
        let url = dir.url.appending(path: name)
        try Data().write(to: url)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try body(FileOutput(handle))
        return url
    }

    /// A package locked as the product does it, with fewer rounds unless asked.
    static func locked(
        _ package: Data, _ password: SecureBytes, in dir: TempDir, version: CFBVersion? = nil,
        parameters: AgileEncryptor.Parameters = Agile.fast
    ) throws -> URL {
        try write("Locked.docx", in: dir) { output in
            try EncryptedPackageWriter.write(
                MappedInput(bytes: package), password: password, to: output, version: version, parameters: parameters,
                isCancelled: { false })
        }
    }

    /// A container with any `EncryptionInfo` and data spaces, and a package of zeros.
    static func made(info: [UInt8]?, dataSpaces: CFBNode? = nil, package: Int? = 64, in dir: TempDir) throws -> URL {
        try write("Made.docx", in: dir) { output in
            let writer = CFBWriter(output: output, version: .v3)
            var root: [CFBNode] = []
            if let info { root.append(.stream(try CFBName("EncryptionInfo"), info)) }
            if let dataSpaces { root.append(dataSpaces) }
            if let package {
                try writer.writeAll(Data(count: package))
                root.append(.largeStream(try CFBName("EncryptedPackage")))
            }
            try writer.finish(root: root)
        }
    }
}

@Suite("Encrypted package")
struct EncryptedPackageWriterTests {
    static let paths = [
        ["EncryptedPackage"], ["EncryptionInfo"], ["\u{06}DataSpaces", "Version"],
        ["\u{06}DataSpaces", "DataSpaceMap"],
        ["\u{06}DataSpaces", "DataSpaceInfo", "StrongEncryptionDataSpace"],
        ["\u{06}DataSpaces", "TransformInfo", "StrongEncryptionTransform", "\u{06}Primary"],
    ]

    @Test(arguments: [(OOXMLFixtures.Size.tiny, CFBVersion.v3), (.small, .v3), (.wide, .v4)])
    func aLockedFileHasItsSixStreamsAndOpens(_ size: OOXMLFixtures.Size, _ version: CFBVersion) throws {
        let dir = try TempDir()
        let package = OOXMLFixtures.docx.package(size)
        let password = randomPassword()
        let url = try TestContainer.locked(package, password, in: dir)
        if let said = try libmagic(url) { #expect(said == "CDFV2 Encrypted") }

        let reader = try CFBReader(mapping: url)
        #expect(reader.version == version)
        for path in Self.paths { #expect(reader.entry(at: path)?.kind == .stream, "\(path)") }
        #expect(try reader.smallStream(at: Self.paths[2]) == DataSpaces.version)
        #expect(try reader.smallStream(at: Self.paths[3]) == DataSpaces.map)
        #expect(try reader.smallStream(at: Self.paths[4]) == DataSpaces.dataSpace)
        #expect(try reader.smallStream(at: Self.paths[5]) == DataSpaces.transform)

        guard case .agile(let descriptor) = try EncryptionInfoReader.read(reader.smallStream(at: Self.paths[1])) else {
            Issue.record("not an Agile file")
            return
        }
        var stream = try reader.largeStream(at: Self.paths[0])
        #expect(try Agile.unlock(stream.readAll(), descriptor, password) == package)
    }

    @Test func theVersionCanBeForced() throws {
        let dir = try TempDir()
        let url = try TestContainer.locked(
            OOXMLFixtures.xlsx.package(.small), randomPassword(), in: dir, version: .v4)
        #expect(try CFBReader(mapping: url).version == .v4)
    }

    /// Nothing that could pass for a container is left behind.
    @Test func aCancelledLockHasNoHeader() throws {
        let dir = try TempDir()
        let url = try TestContainer.write("Cancelled.docx", in: dir) { output in
            #expect(throws: OfficeCryptoError.cancelled) {
                try EncryptedPackageWriter.write(
                    MappedInput(bytes: OOXMLFixtures.docx.package(.small)), password: randomPassword(), to: output,
                    parameters: Agile.fast, isCancelled: { true })
            }
        }
        #expect(throws: CFBError.notCompoundFile) { try CFBReader(mapping: url) }
    }
}
