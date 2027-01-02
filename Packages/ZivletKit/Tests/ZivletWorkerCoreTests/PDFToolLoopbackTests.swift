import EngineTestSupport
import Foundation
import PDFKit
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import ZivletRuntime

/// The PDF tools and the locked conversions from the app's service to the worker and back.
@Suite("PDF tools through the service and the worker")
struct PDFToolLoopbackTests {
    private let user = "zv-" + UUID().uuidString
    private let owner = "zv-" + UUID().uuidString

    private func secrets(_ text: String) -> JobSecrets { JobSecrets(input: JobSecret(utf8: text)) }

    private func published(_ state: JobState?) throws -> URL {
        guard case .succeeded(let output) = state else {
            Issue.record("not saved: \(String(describing: state))")
            throw CancellationError()
        }
        return output.url
    }

    @Test func aMergeTakesEachFilesPasswordAndWipesThem() async throws {
        let rig = try await ProtectWorkerRig()
        let plain = try PDFFixtures.plain(in: rig.dir.url, name: "a.pdf", pages: 1)
        let locked = try PDFFixtures.encrypted(in: rig.dir.url, keyLength: 128, user: user, owner: owner)
        let service = ConversionService(scheduler: rig.scheduler)

        let wrong = await service.runPDFTool(
            [plain, locked], spec: .merge(others: []),
            secrets: [plain: JobSecrets(others: [0: JobSecret(utf8: "not " + owner)])])
        #expect(wrong[plain] == .failed(.wrongPasswordForInput(1)))

        let secret = JobSecret(utf8: owner)
        let states = await service.runPDFTool(
            [plain, locked], spec: .merge(others: []), secrets: [plain: JobSecrets(others: [0: secret])])
        let merged = try #require(PDFDocument(url: try published(states[plain])))
        #expect(merged.pageCount == 3 && !merged.isEncrypted && secret.isWiped)
    }

    @Test func aSplitRunsOneJobPerFile() async throws {
        let rig = try await ProtectWorkerRig()
        let files = try ["a.pdf", "b.pdf"].map { try PDFFixtures.plain(in: rig.dir.url, name: $0, pages: 2) }
        let picture = try rig.dir.file("c.png", "not a pdf")
        let states = await ConversionService(scheduler: rig.scheduler)
            .runPDFTool(files + [picture], spec: .split(.everyPage), secrets: [:])
        for file in files {
            let names = try FileManager.default.contentsOfDirectory(atPath: published(states[file]).path)
            #expect(names.count == 2)
        }
        #expect(states[picture] == .failed(.pairNotSupported(.png, .pdf)))
    }

    /// A failed tool batch is not a conversion: its Retry must not run as one.
    @Test func aFailedToolBatchIsNotRetriedAsAConversion() async throws {
        let rig = try await ProtectWorkerRig()
        let picture = try rig.dir.file("c.png", "not a pdf")
        let service = ConversionService(scheduler: rig.scheduler)
        _ = await service.runPDFTool([picture], spec: .compress(.lossless), secrets: [:])
        var batch: BatchSnapshot?
        for await snapshot in service.snapshots where snapshot.isFinished {
            batch = snapshot
            break
        }
        let finished = try #require(batch)
        #expect(finished.tool == .compress(.lossless))
        #expect(await service.conversionRetry(finished.batch) == nil)
        let retry = PDFToolRetry(files: [picture], spec: .compress(.lossless))
        #expect(await service.takeRetry(of: finished.batch) == .tool(retry))
        #expect(await service.takeRetry(of: finished.batch) == nil)
    }

    /// The batch has one row for a merge, but its Retry needs every file, in order.
    @Test func aFailedMergeIsRetriedWithAllItsFiles() async throws {
        let rig = try await ProtectWorkerRig()
        let plain = try PDFFixtures.plain(in: rig.dir.url, name: "a.pdf", pages: 1)
        let damaged = try rig.dir.file("b.pdf", "%PDF-1.7\nnothing more")
        let service = ConversionService(scheduler: rig.scheduler)
        _ = await service.runPDFTool([plain, damaged], spec: .merge(others: []), secrets: [:])
        for await snapshot in service.snapshots where snapshot.isFinished {
            let retry = PDFToolRetry(files: [plain, damaged], spec: .merge(others: []))
            #expect(await service.takeRetry(of: snapshot.batch) == .tool(retry))
            break
        }
    }

    /// The flow asks for the password and runs the merge again, so the first one has nothing to offer.
    @Test func aMergeThatNeedsAPasswordIsAskedAgainAndHasNoRetry() async throws {
        let rig = try await ProtectWorkerRig()
        let plain = try PDFFixtures.plain(in: rig.dir.url, name: "a.pdf", pages: 1)
        let locked = try PDFFixtures.encrypted(in: rig.dir.url, keyLength: 128, user: user, owner: owner)
        let service = ConversionService(scheduler: rig.scheduler)
        _ = await service.runPDFTool([plain, locked], spec: .merge(others: []), secrets: [:])
        for await snapshot in service.snapshots where snapshot.isFinished {
            #expect(snapshot.isAskedAgain)
            #expect(await service.takeRetry(of: snapshot.batch) == nil)
            break
        }
    }

    /// A file that is optimal already stays as it is, so there is nothing to run again.
    @Test func aFileLeftAsItIsHasNoRetry() async throws {
        let rig = try await ProtectWorkerRig()
        let file = try PDFFixtures.plain(in: rig.dir.url, name: "a.pdf", pages: 1)
        let service = ConversionService(scheduler: rig.scheduler)
        let states = await service.runPDFTool(
            [file], spec: .compress(.fitUnder(bytes: 100_000_000)), secrets: [:])
        #expect(states[file] == .failed(.alreadyOptimal))
        for await snapshot in service.snapshots where snapshot.isFinished {
            #expect(await service.takeRetry(of: snapshot.batch) == nil)
            break
        }
    }

    /// wrong, then right, then the saved pictures; a file with restrictions only is asked with no secret.
    @Test func aLockedPDFBecomesPicturesWithItsPassword() async throws {
        let rig = try await ProtectWorkerRig()
        let locked = try PDFFixtures.encrypted(in: rig.dir.url, keyLength: 128, user: user, owner: owner)
        let restricted = try PDFFixtures.restrictionsOnly(in: rig.dir.url, owner: owner)
        let service = ConversionService(scheduler: rig.scheduler)

        #expect(await service.convert([locked], to: .jpg, secrets: [:])[locked] == .failed(.passwordRequired))
        let wrong = await service.convert([locked], to: .jpg, secrets: [locked: secrets("not " + user)])
        #expect(wrong[locked] == .failed(.wrongPassword))
        let right = await service.convert([locked], to: .jpg, secrets: [locked: secrets(user)])
        let names = try FileManager.default.contentsOfDirectory(atPath: published(right[locked]).path)
        #expect(names.sorted() == ["Page 001.jpg", "Page 002.jpg"])

        let none = await service.convert([restricted], to: .jpg, secrets: [restricted: JobSecrets()])
        #expect(none[restricted] == .failed(.permissionNeeded(.extract, input: 0)))
        let withOwner = await service.convert([restricted], to: .jpg, secrets: [restricted: secrets(owner)])
        _ = try published(withOwner[restricted])
    }
}
