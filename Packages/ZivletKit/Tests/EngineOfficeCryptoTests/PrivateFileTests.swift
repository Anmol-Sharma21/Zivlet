import Foundation
import OfficeTestSupport
import TestSupport
import Testing

@testable import EngineOfficeCrypto

/// Only Zivlet's own files are mapped: a file the user can still change is copied first.
@Suite("Private files")
struct PrivateFileTests {
    let dir: TempDir
    let source: URL
    let target: URL

    init() throws {
        dir = try TempDir()
        source = try dir.file("Report.docx", "what was there")
        target = dir.url.appending(path: ".staged.docx-input")
    }

    private func copy(limit: Int = 1_000, clones: Bool, isCancelled: @escaping () -> Bool = { false }) throws
        -> PrivateFile
    {
        try PrivateFile.copy(of: source, to: target, limit: limit, clones: clones, isCancelled: isCancelled)
    }

    private func mode(_ url: URL) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
    }

    @Test(arguments: [true, false])
    func aCopyKeepsWhatTheSourceHeld(_ clones: Bool) throws {
        let copied = try copy(clones: clones)
        #expect(copied.isClone == clones, "the temporary folder is on a volume that clones")
        let mapped = try MappedInput(mapping: copied)
        try Data("another text, and a longer one".utf8).write(to: source, options: [])
        #expect(mapped.bytes == Data("what was there".utf8))
        #expect(try mode(target) == 0o600)
        try copied.remove()
        try copied.remove()
        #expect(!FileManager.default.fileExists(atPath: target.path))
    }

    /// A file the Finder calls locked, and read-only: its copy is neither, or it could not be removed.
    @Test(arguments: [true, false])
    func theCopyOfALockedFileCanBeRemoved(_ clones: Bool) throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o400, .immutable: true], ofItemAtPath: source.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: source.path) }
        let copied = try copy(clones: clones)
        #expect(try mode(target) == 0o600)
        #expect(try MappedInput(mapping: copied).count == 14)
        try copied.remove()
        #expect(!FileManager.default.fileExists(atPath: target.path))
    }

    @Test(arguments: [true, false])
    func aSourceOverTheLimitLeavesNoCopy(_ clones: Bool) {
        #expect(throws: CFBError.tooLarge) { try copy(limit: 13, clones: clones) }
        #expect(!FileManager.default.fileExists(atPath: target.path))
    }

    @Test func aCancelLeavesNoCopy() {
        #expect(throws: CFBError.cancelled) { try copy(clones: false, isCancelled: { true }) }
        #expect(!FileManager.default.fileExists(atPath: target.path))
    }

    /// Copied byte by byte, a file can change half way; the copy would be torn.
    @Test func aSourceThatChangesDuringTheCopyIsRefused() throws {
        let change = {
            try? Data("something else, and longer".utf8).write(to: source, options: [])
            return false
        }
        #expect(throws: CFBError.unreadable) { try copy(clones: false, isCancelled: change) }
        #expect(!FileManager.default.fileExists(atPath: target.path))
    }

    @Test(arguments: [true, false])
    func onlyARegularFileIsCopiedAndNothingIsOverwritten(_ clones: Bool) throws {
        let link = dir.url.appending(path: "link.docx")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        for other in [link, dir.url, dir.url.appending(path: "none")] {
            #expect(throws: CFBError.unreadable) {
                try PrivateFile.copy(of: other, to: target, limit: 1_000, clones: clones, isCancelled: { false })
            }
        }
        try Data("mine".utf8).write(to: target)
        #expect(throws: CFBError.unwritable) { try copy(clones: clones) }
        #expect(try Data(contentsOf: target) == Data("mine".utf8))
    }

    /// The probe reads the user's own file, so it must live with one that shrinks under it: no mapping, no crash.
    @Test func aFileThatShrinksWhileItIsReadIsRefused() throws {
        let url = try TestContainer.locked(OOXMLFixtures.docx.package(.small), randomPassword(), in: dir)
        let file = try FileBytes(reading: url, limit: OfficeLimits.containerBytes)
        let reader = try CFBReader(file)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: 1_024)
        try handle.close()
        #expect(throws: CFBError.truncated) { try reader.smallStream(at: [OfficeStream.info]) }
        var stream = try reader.largeStream(at: [OfficeStream.package])
        #expect(stream.readAll().count < stream.length)
        #expect(OfficeProbe.classify(url) == .damaged)
    }
}

extension CFBReader {
    /// The tests' own files are theirs alone.
    init(mapping url: URL) throws(CFBError) { try self.init(mapping: PrivateFile.own(url)) }
    init(bytes: Data) throws(CFBError) { try self.init(FileBytes(bytes)) }
}

extension MappedInput {
    init(mapping url: URL) throws(OfficeCryptoError) { try self.init(mapping: PrivateFile.own(url)) }
}
