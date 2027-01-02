import Foundation
import Testing
import ZivletCore
import ZivletEngineKit

@testable import ZivletRuntime

@Suite("Locked files in the conversion service")
struct LockedFilesServiceTests {
    @Test func inspectionsAnswerInDropOrderByFamily() async throws {
        let box = try Sandbox()
        let files = try ["b.docx", "a.pdf", "c.zip", "d.png"].map { try box.file($0) }
        let answers = await ConversionServiceTests.service(box: box).inspectLocks(files)
        #expect(
            answers == [
                .refused(.engineMissing(.office)), .refused(.engineMissing(.pdf)),
                .refused(.engineMissing(.archive)), .refused(.unsupportedInput(.unknownFormat)),
            ])
    }

    /// The worker stops itself when a file makes it use too much memory, and takes every answer of that request along.
    @Test func aFileThatStopsTheWorkerSpoilsNoOtherAnswer() async throws {
        let box = try Sandbox()
        let files = try ["a.zip", "bad.zip", "c.zip"].map { try box.file($0) }
        let isBad = { (file: URL) in file.lastPathComponent == "bad.zip" }
        let expected: [ProtectInspection] = [.plain, .refused(.workerCrashed), .plain]
        // The service answers with a refusal for each file; the connection itself throws.
        let refusing = await LockReading.answers(for: files) { group in
            group.map { _ in group.contains(where: isBad) ? .refused(.workerCrashed) : .plain }
        }
        #expect(refusing == expected)
        let throwing = await LockReading.answers(for: files) { group in
            if group.contains(where: isBad) { throw JobError.workerCrashed }
            return group.map { _ in .plain }
        }
        #expect(throwing == expected)
    }

    @Test func otherRefusalsAreNotAskedForTwice() async throws {
        let box = try Sandbox()
        let files = try ["a.zip", "b.zip"].map { try box.file($0) }
        var requests = 0
        let answers = await LockReading.answers(for: files) { group in
            requests += 1
            return group.map { _ in .refused(.engineMissing(.archive)) }
        }
        #expect(answers == files.map { _ in .refused(.engineMissing(.archive)) } && requests == 1)
    }

    @Test func aConversionWithSecretsGivesEachFilesEndAndWipesThem() async throws {
        let box = try Sandbox()
        let photo = try box.media("a.heic")
        let refused = try box.media("c.mp3")
        let secrets = [photo, refused].map { ($0, JobSecrets(input: JobSecret(utf8: "zv-secret"))) }
        let held = Dictionary(uniqueKeysWithValues: secrets)
        let states = await ConversionServiceTests.service(box: box).convert([photo, refused], to: .jpg, secrets: held)
        guard case .succeeded(let output) = states[photo] else {
            Issue.record("not converted: \(states)")
            return
        }
        #expect(output.url.lastPathComponent == "a.jpg")
        #expect(states[refused] == .failed(.pairNotSupported(.mp3, .jpg)))
        #expect(held.values.allSatisfy { $0.all.allSatisfy(\.isWiped) })
    }

    /// The app asks for the password again instead of running the same files without one.
    @Test func aFailedLockedBatchCanBeAskedForAgain() async throws {
        let box = try Sandbox()
        let refused = try box.media("c.mp3")
        let service = ConversionServiceTests.service(box: box)
        _ = await service.convert([refused], to: .jpg, secrets: [refused: JobSecrets(input: JobSecret(utf8: "x"))])
        var finished: BatchID?
        for await snapshot in service.snapshots where snapshot.isFinished {
            finished = snapshot.batch
            break
        }
        let batch = try #require(finished)
        #expect(await service.conversionRetry(batch) == ConversionRetry(files: [refused], target: .jpg))
        #expect(await service.conversionRetry(batch) == nil)
    }

    /// A ZIP starts with a file, or, when it is empty or in parts, with one of two other marks.
    @Test(arguments: ["PK\u{3}\u{4}", "PK\u{5}\u{6}", "PK\u{7}\u{8}"]) func aZipIsLockedByItsContent(start: String)
        throws
    {
        let box = try Sandbox()
        let file = try box.file("site.zip")
        try Data((start + "rest of it").utf8).write(to: file)
        let plan = JobRequestFactory(fallbackFolder: box.dir).protectRequests(
            for: [file], spec: ProtectSpec(mode: .lock(nil), cipher: .zipCryptoWeak))
        #expect(plan.requests.map(\.input.format) == [.zip] && plan.rejections.isEmpty)
        #expect(plan.requests.first?.operation == .protect(ProtectSpec(mode: .lock(nil), cipher: .zipCryptoWeak)))
    }

    @Test(arguments: ["a.docx", "a.zip"])
    func otherContentIsRefused(name: String) throws {
        let box = try Sandbox()
        let plan = JobRequestFactory(fallbackFolder: box.dir).protectRequests(
            for: [try box.file(name)], spec: ProtectSpec(mode: .lock(nil)))
        #expect(plan.requests.isEmpty)
        #expect(plan.rejections.map(\.error) == [.unsupportedInput(.contentMismatch)])
    }
}
