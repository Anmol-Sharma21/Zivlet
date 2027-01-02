import ArchiveTestSupport
import Foundation
import TestSupport
import Testing
import WorkerTestSupport
import ZivletCore
import ZivletEngineKit

@testable import ZivletRuntime

/// EXTRACT from the drop to the published folder, through a loopback worker with the real engine.
@Suite("Extract through the worker") struct ExtractServiceTests {
    private func last(of service: ConversionService) async -> BatchSnapshot? {
        for await snapshot in service.snapshots where snapshot.isFinished { return snapshot }
        return nil
    }

    private func zip(_ rig: ArchiveWorkerRig, _ name: String, _ entries: [TestEntry]) throws -> URL {
        try ArchiveWriter.write(.zip, entries, to: rig.dir.url.appending(path: name))
    }

    private func names(_ folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    @Test func threeArchivesOneOfThemDamaged() async throws {
        let rig = try await ArchiveWorkerRig()
        let service = rig.conversions()
        let photos = try zip(rig, "Photos.zip", [.file("Photos/a.txt", "one")])
        let two = try zip(rig, "two.zip", [.file("a"), .file("b"), .symlink("l", to: "a"), .symlink("m", to: "/a")])
        let bad = try rig.dir.file("bad.7z", "not an archive")
        await service.extract([photos, bad, two])
        let snapshot = try #require(await last(of: service))
        #expect(snapshot.isExtraction && snapshot.items.map(\.name) == ["Photos.zip", "bad.7z", "two.zip"])
        #expect(snapshot.outputs.map(\.url.lastPathComponent) == ["Photos", "two Extracted"])
        let shown = BatchPresentation.make(snapshot)
        #expect(shown.title == "Extracted 2 of 3 archives" && shown.notes == ["1 item was left out: 1 link."])
        #expect(try names(rig.dir.url.appending(path: "two Extracted")) == ["a", "b", "l"])
        #expect(await service.extractRetry(snapshot.batch) == [bad])
        #expect(await service.extractRetry(snapshot.batch) == nil)
        #expect(try names(rig.dir.url).allSatisfy { !$0.hasPrefix(".zivlet") })
        #expect(FileManager.default.fileExists(atPath: photos.path))
    }

    /// A name that is taken is never written into.
    @Test func whatIsThereStaysAsItIs() async throws {
        let rig = try await ArchiveWorkerRig()
        let service = rig.conversions()
        try rig.dir.file("Photos/mine.txt", "mine")
        await service.extract([try zip(rig, "Photos.zip", [.file("Photos/a.txt", "one")])])
        let output = try #require(await last(of: service)?.outputs.first)
        #expect(output.url.lastPathComponent == "Photos 2")
        #expect(try names(rig.dir.url.appending(path: "Photos")) == ["mine.txt"])
    }

    @Test func aSetIsOneItemAndComesBackWhole() async throws {
        let rig = try await ArchiveWorkerRig()
        let service = rig.conversions()
        let data = Data.noise(50_000)
        let parts = try RAR5Writer.volumes("big.bin", data, count: 3).enumerated().map { index, bytes in
            let url = rig.dir.url.appending(path: "set.part\(index + 1).rar")
            try bytes.write(to: url)
            return url
        }
        await service.extract([parts[2], parts[0], parts[1]])
        let output = try #require(await last(of: service)?.outputs.first)
        #expect(output.url.lastPathComponent == "big.bin")
        #expect(try Data(contentsOf: output.url) == data)
        await service.extract([parts[0], parts[1]])
        let second = try #require(await last(of: service))
        #expect(second.failures.map(\.error) == [.unsupportedInput(.missingParts)])
        #expect(await service.takeRetry(of: second.batch) == .extract([parts[0], parts[1]]))
    }

    @Test func aLockedOneOpensWithItsPassword() async throws {
        let rig = try await ArchiveWorkerRig()
        let service = rig.conversions()
        let locked = try ArchiveWriter.write(
            .zipAES(password: "abc"), [.file("a.txt", "one")], to: rig.dir.url.appending(path: "l.zip"))
        let wrong = JobSecrets(input: JobSecret(utf8: "no"))
        #expect(await service.extract([locked], secrets: [locked: wrong]) == [locked: .failed(.wrongPassword)])
        #expect(wrong.all.allSatisfy { $0.isWiped })
        let right = JobSecrets(input: JobSecret(utf8: "abc"))
        let states = await service.extract([locked], secrets: [locked: right])
        #expect(states[locked]?.published?.url.lastPathComponent == "a.txt")
        #expect(right.all.allSatisfy { $0.isWiped })
    }
}
