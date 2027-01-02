import Darwin
import Foundation
import TestSupport
import Testing
import ZivletCore

@testable import ZivletEngineKit

/// The policy's answers on real volumes: only they decide which two names are one. The Mac's own (APFS) always runs;
/// the others are small disk images, and a test that cannot have one says so as a cancelled test.
@Suite("Archive names on real disks", .serialized)
struct ArchiveDiskTests {
    private static let others: [DiskImage.FileSystem?] = [nil] + DiskImage.FileSystem.allCases.map(Optional.some)

    private func withVolume(_ fileSystem: DiskImage.FileSystem?, _ body: (URL) throws -> Void) throws {
        guard let fileSystem else { return try withScratchFolder(body) }
        guard try DiskImage.with(fileSystem, body) != nil else {
            try Test.cancel("No \(fileSystem.rawValue) disk image can be made here.")
        }
    }

    /// Every item is new where it lands, folders and the ones only implied included, and nothing appears elsewhere.
    @Test(arguments: others) func everyItemIsNewOnTheDisk(fileSystem: DiskImage.FileSystem?) throws {
        try withVolume(fileSystem) { volume in
            let root = volume.appending(path: "root", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            let before = Set(try FileManager.default.contentsOfDirectory(atPath: volume.path))
            let written = DiskWriter.write(
                try decisions(for: HostileEntries.make(2_000, seed: 7), root: root), to: root)
            #expect(written.files > 200 && written.folders > 200, "\(written.files) files, \(written.folders) folders")
            #expect(written.folderTwins > 20, "\(written.folderTwins) folders met again under another spelling")
            #expect(written.clashes == [])
            #expect(written.refused == [])
            let after = Set(try FileManager.default.contentsOfDirectory(atPath: volume.path))
            #expect(after.subtracting(before).filter { !$0.hasPrefix(".") } == [])
        }
    }

    /// Where the disk sees one name, the key does too; macOS folds more than lower case does (ß and ss, ﬁ and fi).
    @Test(arguments: others) func theKeyIsAtLeastAsStrictAsTheDisk(fileSystem: DiskImage.FileSystem?) throws {
        try withVolume(fileSystem) { volume in
            var twins = 0
            for value in UInt32(0xA0)...0xFFFF {
                guard let scalar = Unicode.Scalar(value), scalar.properties.changesWhenCaseMapped else { continue }
                let name = String(scalar)
                let file = volume.path + "/" + name
                let descriptor = open(file, O_CREAT | O_EXCL | O_WRONLY, 0o600)
                guard descriptor >= 0 else { continue }
                close(descriptor)
                defer { unlink(file) }
                for twin in [name.lowercased(), name.uppercased(), scalar.properties.titlecaseMapping]
                where twin != name && access(volume.path + "/" + twin, F_OK) == 0 {
                    twins += 1
                    #expect(ArchiveNames.key(name) == ArchiveNames.key(twin), "U+\(String(value, radix: 16))")
                }
            }
            guard fileSystem != .caseSensitiveAPFS else { return }
            // FAT folds far fewer letters than the others.
            #expect(
                twins > ([.fat, .fat32].contains(fileSystem) ? 50 : 500),
                "only \(twins) twins: is this volume case-sensitive?")
        }
    }

    /// FAT and exFAT take these for one name (`Scripts/name-sweep.sh`): they do not mind the order of marks, and the iota
    /// below is one for them, also beside a Korean vowel or final on its own.
    @Test(arguments: [
        ("a\u{345}\u{1161}", "a\u{1161}\u{345}"), ("a\u{345}\u{11A8}", "a\u{11A8}\u{345}"),
        ("\u{1100}\u{345}\u{1161}", "\u{AC00}\u{345}"), ("i\u{307}\u{345}\u{1161}", "i\u{307}\u{1161}\u{345}"),
        ("\u{92B}\u{93C}\u{93F}", "\u{92B}\u{93F}\u{93C}"),
    ])
    func theOrderOfMarksMakesNoOtherName(one: String, other: String) {
        #expect(ArchiveNames.key(one) == ArchiveNames.key(other))
    }

    @Test func lettersInAnotherOrderAreAnotherName() {
        #expect(ArchiveNames.key("\u{3BC}\u{3B1}\u{3CA}") != ArchiveNames.key("\u{3BC}\u{3CA}\u{3B1}"))
        #expect(ArchiveNames.key("\u{3B1}\u{301}\u{3B9}") != ArchiveNames.key("\u{3B1}\u{3B9}\u{301}"))
    }

    /// HFS+ looks names up without these characters.
    @Test func theKeySkipsWhatHFSPlusSkips() throws {
        try withVolume(.hfsPlus) { volume in
            var skipped = 0
            #expect(FileManager.default.createFile(atPath: volume.path + "/ab", contents: nil))
            for value in UInt32(0x80)...0xFFFF {
                guard let scalar = Unicode.Scalar(value) else { continue }
                let twin = "a" + String(scalar) + "b"
                guard access(volume.path + "/" + twin, F_OK) == 0 else { continue }
                skipped += 1
                #expect(ArchiveNames.key(twin) == "ab", "U+\(String(value, radix: 16))")
            }
            #expect(skipped >= 15, "\(skipped) characters")
        }
    }
}

/// Makes what the policy allows, one exclusive step at a time, as the extractor must.
private struct DiskWriter {
    var files = 0
    var folders = 0
    var folderTwins = 0
    /// A name the policy called free and the disk did not.
    var clashes: [String] = []
    /// Anything else the disk refused.
    var refused: [String] = []
    private var made: Set<[UInt8]> = []

    static func write(_ decisions: [EntryDecision], to root: URL) -> DiskWriter {
        var writer = DiskWriter()
        for decision in decisions {
            switch decision {
            case .write(let place), .copy(_, let place): writer.write(place, in: root.path)
            case .link, .skip: continue
            }
        }
        return writer
    }

    private mutating func write(_ place: ArchiveDestination, in root: String) {
        let parts = place.parts
        guard !parts.contains(".."), !parts.contains(where: { $0.utf8.contains(UInt8(ascii: "/")) }) else {
            return refused.append("unsafe: \(parts)")
        }
        var path = root
        for (index, part) in parts.enumerated() {
            path += "/" + part
            let isFolder = place.isFolder || index < parts.count - 1
            if isFolder, made.contains(Array(path.utf8)) {
                if index == parts.count - 1 { folderTwins += 1 }
                continue
            }
            guard make(path, isFolder: isFolder) else { return }
        }
    }

    private mutating func make(_ path: String, isFolder: Bool) -> Bool {
        let descriptor = isFolder ? -1 : open(path, O_CREAT | O_EXCL | O_NOFOLLOW | O_WRONLY, 0o600)
        let isMade = isFolder ? mkdir(path, 0o700) == 0 : descriptor >= 0
        guard isMade else {
            let line = "\(path.split(separator: "/").suffix(2)): \(errno)"
            if errno == EEXIST { clashes.append(line) } else { refused.append(line) }
            return false
        }
        if isFolder {
            folders += 1
            made.insert(Array(path.utf8))
        } else {
            files += 1
            close(descriptor)
        }
        return true
    }
}
