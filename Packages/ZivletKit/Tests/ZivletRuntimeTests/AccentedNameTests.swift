import Darwin
import Foundation
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import ZivletRuntime

/// exFAT lists "é" in another form than it was written in and then does not remove the name it listed (once a file from
/// a locked ZIP stayed in a hidden folder after a reported success).
@Suite("Accented names on every kind of drive")
struct AccentedNameTests {
    private static let limit = Duration.seconds(5)

    private func on(_ fileSystem: DiskImage.FileSystem, _ body: (URL) throws -> Void) throws {
        if try DiskImage.with(fileSystem, body) == nil {
            try Test.cancel("No \(fileSystem.rawValue) disk image can be made here.")
        }
    }

    private func names(on fileSystem: DiskImage.FileSystem) -> [String] {
        AccentedNames.all + [AccentedNames.misordered]
            + (fileSystem == .fat || fileSystem == .fat32 ? [] : [AccentedNames.nukta])
    }

    /// A worker's leftovers: files, folders and folders in folders, as `open` and `mkdir` make them.
    private func fill(_ folder: String, _ names: [String]) {
        for name in names {
            #expect(AccentedNames.makeFile("\(folder)/\(name).txt"))
            #expect(AccentedNames.makeFolder("\(folder)/\(name)"))
            #expect(AccentedNames.makeFolder("\(folder)/\(name)/\(name) in"))
            #expect(AccentedNames.makeFile("\(folder)/\(name)/\(name) in/\(name).txt"))
            #expect(symlink("../..", "\(folder)/\(name)/\(name) link") == 0)
        }
    }

    @Test(arguments: DiskImage.FileSystem.allCases)
    func stagingIsRemovedAtOnce(fileSystem: DiskImage.FileSystem) throws {
        try on(fileSystem) { volume in
            for isReaped in [false, true] {
                let workspace = try Publisher().claimStaging(for: JobID(), in: volume, as: .zip)
                fill(workspace.stagedFile.deletingLastPathComponent().path, names(on: fileSystem))
                let held = try StagingDirectory.claimHeld(for: workspace.stagedFile)
                fill(held.path, names(on: fileSystem))
                let start = ContinuousClock.now
                if isReaped {
                    #expect(OrphanReaper.removeStaging(workspace.stagedFile, volume: nil) == .removed)
                } else {
                    #expect(throws: Never.self) { try Publisher().discard(workspace) }
                }
                #expect(ContinuousClock.now - start < Self.limit)
                #expect(try AccentedNames.listing(volume).isEmpty)
            }
        }
    }

    /// Nobody can remove this one on FAT: that must be said, and at once.
    @Test func whatCannotBeRemovedFailsAtOnce() throws {
        try on(.fat32) { volume in
            let workspace = try Publisher().claimStaging(for: JobID(), in: volume, as: .zip)
            let folder = workspace.stagedFile.deletingLastPathComponent()
            #expect(AccentedNames.makeFile("\(folder.path)/\(AccentedNames.nukta)"))
            let start = ContinuousClock.now
            #expect(throws: JobError.self) { try Publisher().discard(workspace) }
            #expect(ContinuousClock.now - start < Self.limit)
        }
    }

    /// Of the forms a name can have, the one that the Finder, `rm` and FileManager can handle.
    @Test(arguments: DiskImage.FileSystem.allCases)
    func aResultCanBeRemovedWithOtherTools(fileSystem: DiskImage.FileSystem) throws {
        try on(fileSystem) { volume in
            for name in AccentedNames.all + [AccentedNames.nukta] {
                for isFolder in [false, true] {
                    let published = try publish(name, isFolder: isFolder, in: volume)
                    #expect(published.url.lastPathComponent == (isFolder ? name : name + ".txt"))
                    let again = try publish(name, isFolder: isFolder, in: volume)
                    #expect(again.url.lastPathComponent == (isFolder ? name + " 2" : name + " 2.txt"))
                    #expect(try AccentedNames.rmLeaves(AccentedNames.listing(volume)[0], in: volume) == [])
                    #expect(throws: Never.self) {
                        try FileManager.default.removeItem(
                            atPath: volume.path + "/" + AccentedNames.listing(volume)[0])
                    }
                    #expect(try AccentedNames.listing(volume).isEmpty)
                }
            }
        }
    }

    /// An archive's one top item, whose name the drive lists with two marks swapped.
    @Test(arguments: DiskImage.FileSystem.allCases, [false, true])
    func anExtractedItemKeepsItsNameOnEveryDrive(fileSystem: DiskImage.FileSystem, isFolder: Bool) throws {
        try on(fileSystem) { volume in
            for word in AccentedNames.swapped {
                let name = isFolder ? word : word + ".txt"
                let inside = word + " in.txt"
                for counted in [name, isFolder ? word + " 2" : word + " 2.txt"] {
                    let source = volume.appending(path: "archive.zip")
                    let request = try JobRequest(
                        input: InputItem(url: source, format: .zip, byteCount: 4), operation: .extract(ExtractSpec()),
                        destination: volume)
                    let folder = try StagedFolder.make(for: Publisher().claimStaging(for: request))
                    let item = StoredName.form(folder.appending(path: name))
                    #expect(isFolder ? AccentedNames.makeFolder(item.path) : AccentedNames.makeFile(item.path))
                    if isFolder {
                        #expect(AccentedNames.makeFile(StoredName.form(item.appending(path: inside)).path))
                    }
                    let output = StagedOutput(
                        format: .zip, url: folder, byteCount: 4, itemCount: isFolder ? 2 : 1, isTree: true,
                        publishedItem: name)
                    let published = try Publisher().publish(output, for: request)
                    #expect(published.url.lastPathComponent == counted)
                    #expect(AccentedNames.written(published.url) == counted)
                    if isFolder { #expect(try AccentedNames.writtenNames(published.url) == [inside]) }
                }
                #expect(try AccentedNames.listing(volume).count == 2)
                // Not with FileManager, which exFAT does not let remove these, whoever wrote them.
                for left in try AccentedNames.listing(volume) { try HiddenCopy.remove(volume.appending(path: left)) }
            }
        }
    }

    /// exFAT and FAT know U+F022 as ":" and list it so; the worker says what the archive has. A published name has no ":".
    @Test(arguments: DiskImage.FileSystem.allCases, [false, true])
    func anItemWithAStandInIsPublished(fileSystem: DiskImage.FileSystem, isFolder: Bool) throws {
        try on(fileSystem) { volume in
            let name = "caf\u{E9}\u{F022}x"
            let request = try JobRequest(
                input: InputItem(url: volume.appending(path: "archive.zip"), format: .zip, byteCount: 4),
                operation: .extract(ExtractSpec()), destination: volume)
            let folder = try StagedFolder.make(for: Publisher().claimStaging(for: request))
            let item = StoredName.form(folder.appending(path: name))
            #expect(isFolder ? AccentedNames.makeFolder(item.path) : AccentedNames.makeFile(item.path))
            if isFolder { #expect(AccentedNames.makeFile(item.path + "/in.txt")) }
            let output = StagedOutput(
                format: .zip, url: folder, byteCount: 4, itemCount: isFolder ? 2 : 1, isTree: true, publishedItem: name)
            let published = try Publisher().publish(output, for: request)
            let isOnFAT = [.exFAT, .fat, .fat32].contains(fileSystem)
            #expect(published.url.lastPathComponent == (isOnFAT ? "caf\u{E9}-x" : name))
            #expect(access(published.url.path + (isFolder ? "/in.txt" : ""), F_OK) == 0)
        }
    }

    /// Only the item that is there, by its own name.
    @Test(arguments: [DiskImage.FileSystem.exFAT, .fat32])
    func anotherNameThanTheItemsIsRefused(fileSystem: DiskImage.FileSystem) throws {
        try on(fileSystem) { volume in
            for name in ["\u{915}\u{93C}", "\u{915}\u{93F}", ".", "..", "", "a/../\u{915}\u{93C}\u{93F}"] {
                let workspace = try Publisher().claimStaging(for: JobID(), in: volume, as: .zip)
                let folder = try StagedFolder.make(replacing: workspace.stagedFile)
                #expect(AccentedNames.makeFile("\(folder.path)/\u{915}\u{93C}\u{93F}"))
                let output = StagedOutput(
                    format: .zip, url: folder, byteCount: 4, itemCount: 1, isTree: true, publishedItem: name)
                #expect(throws: TreePublishTests.notAlone) {
                    try Publisher().publish(
                        output, as: OutputName(stem: "archive", ext: nil), in: volume, quarantine: nil,
                        writerIsGone: false)
                }
                try Publisher().discard(workspace)
            }
            #expect(try AccentedNames.listing(volume).isEmpty)
        }
    }

    /// A converted file and a folder of pages, each named after its source, the second of each with a counter.
    @Test(arguments: DiskImage.FileSystem.allCases)
    func convertedFilesAndPagesKeepTheirNames(fileSystem: DiskImage.FileSystem) throws {
        try on(fileSystem) { volume in
            for word in AccentedNames.swapped {
                for stem in [word, word + " 2"] {
                    let file = try publish(word, isFolder: false, in: volume)
                    #expect(AccentedNames.written(file.url) == stem + ".txt")
                }
                let source = volume.appending(path: word + ".png")
                let request = try JobRequest(
                    input: InputItem(url: source, format: .png, byteCount: 4, quarantine: nil),
                    operation: .convert(.jpg), destination: volume)
                let pages = ["\(word) 1.jpg", "\(word) 2.jpg"]
                var folders: [String?] = []
                for _ in 1...2 {
                    let folder = try StagedFolder.make(for: Publisher().claimStaging(for: request))
                    for page in pages {
                        let item = try StagedFolder.createItem(named: page, in: folder)
                        try item.write(contentsOf: Data("page".utf8))
                        try item.close()
                    }
                    let published = try Publisher().publish(
                        StagedOutput(format: .jpg, url: folder, byteCount: 8, itemCount: 2), for: request)
                    #expect(try AccentedNames.writtenNames(published.url) == Set(pages))
                    folders.append(AccentedNames.written(published.url))
                }
                #expect(folders == ["\(word) JPG Pages", "\(word) JPG Pages 2"])
            }
        }
    }

    private func publish(_ name: String, isFolder: Bool, in volume: URL) throws -> PublishedOutput {
        let staged = try StagingDirectory.claim(in: volume, job: JobID(), ext: "txt")
        guard isFolder else {
            try Data("data".utf8).write(to: staged)
            return try Publisher().publish(
                StagedOutput(format: .txt, url: staged, byteCount: 4), as: OutputName(stem: name, ext: "txt"),
                in: volume, quarantine: nil, writerIsGone: false)
        }
        let folder = try StagedFolder.make(replacing: staged)
        #expect(AccentedNames.makeFolder("\(folder.path)/in"))
        #expect(AccentedNames.makeFile("\(folder.path)/in/Caf\u{E9}"))
        return try Publisher().publish(
            StagedOutput(format: .zip, url: folder, byteCount: 4, itemCount: 2, isTree: true),
            as: OutputName(stem: name, ext: nil), in: volume, quarantine: nil, writerIsGone: false)
    }

    /// A published output that cannot be stamped is taken back.
    @Test func anOutputIsTakenBack() throws {
        struct NoStamp: Error {}
        try on(.exFAT) { volume in
            let publisher = Publisher(
                namer: OutputNamer(), registry: .standard,
                stamp: { _ throws(JobError) in throw .publishFailed(errno: EIO) })
            let staged = try StagingDirectory.claim(in: volume, job: JobID(), ext: "txt")
            let output = StagedOutput(format: .txt, url: staged, byteCount: 0)
            #expect(throws: JobError.self) {
                try publisher.publish(
                    output, as: OutputName(stem: "\u{E9}", ext: "txt"), in: volume, quarantine: nil,
                    writerIsGone: false)
            }
            #expect(try AccentedNames.listing(volume).isEmpty)
        }
    }

    /// exFAT leaves a file there twice when it is renamed by some of the names it lists.
    @Test(arguments: DiskImage.FileSystem.allCases)
    func aFileIsRenamedWhateverItsForm(fileSystem: DiskImage.FileSystem) throws {
        try on(fileSystem) { volume in
            for name in names(on: fileSystem) {
                #expect(AccentedNames.makeFile("\(volume.path)/\(name)"))
                let listed = volume.appending(path: try AccentedNames.listing(volume)[0])
                let plain = volume.appending(path: "plain")
                #expect(ExclusiveRename.rename(listed, to: plain) == nil)
                #expect(try AccentedNames.listing(volume) == ["plain"])
                #expect(unlink(plain.path) == 0)
                #expect(symlink("nowhere", "\(volume.path)/\(name)") == 0)
                let link = volume.appending(path: try AccentedNames.listing(volume)[0], directoryHint: .notDirectory)
                #expect(ExclusiveRename.rename(link, to: plain) == nil)
                #expect(try AccentedNames.listing(volume) == ["plain"] && unlink(plain.path) == 0)
            }
        }
    }
}
