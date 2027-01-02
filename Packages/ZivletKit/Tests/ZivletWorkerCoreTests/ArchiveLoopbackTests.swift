import ArchiveTestSupport
import Darwin
import EngineArchive
import Foundation
import TestSupport
import Testing
import WorkerTestSupport
import ZivletCore
import ZivletEngineKit
import ZivletIPC

@testable import ZivletRuntime
@testable import ZivletWorkerCore

/// The app's scheduler with the real archive engine in a loopback worker, every request and reply as JSON.
struct ArchiveWorkerRig {
    let dir: TempDir
    let scheduler: JobScheduler
    let connection: WorkerConnection

    init(crash: LoopbackTransport.CrashRule = .never) async throws {
        dir = try TempDir(prefix: "zivlet-archive-worker")
        let service = WorkerService(
            engines: [ArchiveEngine()], archives: ArchiveInspector(), creator: ZipCreator(), onIdle: {})
        connection = WorkerConnection(transport: LoopbackTransport(service: service, crash: crash))
        let capability = try #require(try await connection.capabilities().engine(.archive))
        scheduler = JobScheduler(
            engines: [RemoteEngine(capability: capability, connection: connection)],
            lanes: .standard(performanceCores: 4), records: nil, processes: SystemProcesses(), clock: { .zero })
    }

    func request(_ source: URL, _ format: FormatID, _ operation: JobOperation, quarantine: Data? = nil) throws
        -> JobRequest
    {
        let item = try InputItem(url: source, format: format, byteCount: 1, quarantine: quarantine)
        return try JobRequest(input: item, operation: operation, destination: dir.url)
    }

    /// The app's service with this worker, as `ConversionService.standard` makes it, but with no job records on disk.
    func conversions() -> ConversionService {
        let worker = WorkerSelection(workerBundle: dir.url, verify: { _ in }, connection: connection)
        let engines = ConversionService.standardEngines(worker: worker)
        return ConversionService(
            scheduler: JobScheduler(engines: engines, records: nil), engines: engines, worker: worker,
            locker: LockService(selection: worker, records: nil))
    }

    /// Runs one job and returns its last state.
    func run(_ request: JobRequest, _ secrets: JobSecrets? = nil) async -> JobState {
        let batch = await scheduler.submit(
            [request], secrets: secrets.map { BatchSecrets.shared($0, for: [request.id]) })
        var last = JobState.queued
        for await event in scheduler.events {
            if case .changed(batch, request.id, let state) = event { last = state }
            if case .finished(batch) = event { break }
        }
        await scheduler.waitUntilIdle()
        return last
    }
}

@Suite("Archive jobs through the worker")
struct ArchiveLoopbackTests {
    @Test(arguments: [
        ("site.zip", FormatID.zip, FormatID.tar, "site.tar"), ("backup.tar.gz", .gz, .zip, "backup.zip"),
        ("site.zip", .zip, .gz, "site.tar.gz"),
    ])
    func aConvertedArchiveIsPublishedWithItsQuarantine(
        name: String, from: FormatID, to: FormatID, published: String
    ) async throws {
        let rig = try await ArchiveWorkerRig()
        let source = try ArchiveWriter.write(
            from == .zip ? .zip : .tar(filter: "gzip"), [.file("a.txt"), .symlink("l", to: "/etc")],
            to: rig.dir.url.appending(path: name))
        let quarantine = Data("0081;00000000;Safari;".utf8)

        let state = await rig.run(try rig.request(source, from, .convert(to), quarantine: quarantine))

        guard case .succeeded(let output) = state else {
            Issue.record("\(state)")
            return
        }
        #expect(output.url.lastPathComponent == published && output.skipped == SkippedItems([.link: 1]))
        var value = [UInt8](repeating: 0, count: 64)
        let count = getxattr(output.url.path, "com.apple.quarantine", &value, value.count, 0, XATTR_NOFOLLOW)
        #expect(Data(value.prefix(max(0, count))).starts(with: Data("0081;".utf8)))
    }

    @Test func theWorkerSaysWhichZipsAreLocked() async throws {
        let rig = try await ArchiveWorkerRig()
        let file = { (name: String) in rig.dir.url.appending(path: name) }
        let plain = try ArchiveWriter.write(.zip, [.file("a")], to: file("plain.zip"))
        let locked = try ArchiveWriter.write(.zipAES(password: "pw"), [.file("a")], to: file("locked.zip"))
        #expect(
            try await rig.connection.inspectArchives([plain, locked])
                == [
                    .read(ArchiveFacts(entryCount: 1, filledCount: 1, encryptedCount: 0, weakCount: 0)),
                    .read(ArchiveFacts(entryCount: 1, filledCount: 1, encryptedCount: 1, weakCount: 0)),
                ])
    }

    /// A drop on LOCK · UNLOCK from its first look to the published files: each family asks its own engine, a ZIP is
    /// locked and unlocked under the tool's names, and the card knows how.
    @Test func aZipIsLockedAndUnlockedThroughTheService() async throws {
        let rig = try await ArchiveWorkerRig()
        let service = rig.conversions()
        let file = { (name: String) in rig.dir.url.appending(path: name) }
        let site = try ArchiveWriter.write(.zip, [.file("a", "data")], to: file("site.zip"))
        let pdf = file("b.pdf")
        try Data("%PDF-1.7".utf8).write(to: pdf)
        #expect(await service.inspectLocks([pdf, site]) == [.refused(.engineMissing(.pdf)), .plain])

        let password = "zv-" + UUID().uuidString
        let lock = ProtectSpec(mode: .lock(nil), cipher: .zipCryptoWeak)
        let locked = await service.protect(
            [site], spec: lock, secrets: [site: JobSecrets(newUser: JobSecret(utf8: password))])
        #expect(locked[site]?.published?.url.lastPathComponent == "site Locked.zip")
        let result = file("site Locked.zip")
        #expect(await service.inspectLocks([result, site]) == [.locked(restrictionsOnly: false), .plain])
        let weak = ArchiveFacts(entryCount: 1, filledCount: 1, encryptedCount: 1, weakCount: 1)
        #expect(try await rig.connection.inspectArchives([result]) == [.read(weak)])

        let unlocked = await service.protect(
            [result], spec: ProtectSpec(mode: .unlock),
            secrets: [result: JobSecrets(input: JobSecret(utf8: password))])
        #expect(unlocked[result]?.published?.url.lastPathComponent == "site Unlocked.zip")
        #expect(await service.inspectLocks([file("site Unlocked.zip")]) == [.plain])
        for await snapshot in service.snapshots where snapshot.isFinished {
            #expect(snapshot.cipher == .zipCryptoWeak && snapshot.protect == .lock(nil))
            break
        }
    }

    @Test func aBombLeavesNothingBehind() async throws {
        let rig = try await ArchiveWorkerRig()
        let source = try ArchiveWriter.write(
            .zip, [.file("a", Data(count: 200_000_000))], to: rig.dir.url.appending(path: "bomb.zip"))
        #expect(
            await rig.run(try rig.request(source, .zip, .convert(.tar))) == .failed(.unsupportedInput(.archiveBomb)))
        #expect(try FileManager.default.contentsOfDirectory(atPath: rig.dir.url.path) == ["bomb.zip"])
    }
}
