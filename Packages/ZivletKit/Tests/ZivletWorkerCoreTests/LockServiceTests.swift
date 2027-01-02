import ArchiveTestSupport
import Darwin
import Foundation
import Synchronization
import TestSupport
import Testing
import WorkerTestSupport
import ZivletCore
import ZivletEngineKit
import ZivletIPC

@testable import ZivletRuntime

/// LOCK on any files from the app's service to the published ZIP, through a loopback worker with the real engine.
@Suite("Lock any files through the worker")
struct LockServiceTests {
    private static let quarantine = Data("0083;00000000;Safari;".utf8)
    private let password = "zv-" + UUID().uuidString

    private func secrets() -> JobSecrets { JobSecrets(newUser: JobSecret(utf8: password)) }

    /// The batch's last snapshot, once it is finished.
    private func last(of service: ConversionService) async -> BatchSnapshot? {
        for await snapshot in service.snapshots where snapshot.isFinished { return snapshot }
        return nil
    }

    private func mark(_ url: URL) {
        let status = Self.quarantine.withUnsafeBytes {
            setxattr(url.path, Publisher.quarantineName, $0.baseAddress, $0.count, 0, 0)
        }
        #expect(status == 0)
    }

    private func hidden(_ folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix(".zivlet") }
    }

    @Test func aMixedDropBecomesOneLockedZipBesideItsFirstItem() async throws {
        let rig = try await ArchiveWorkerRig()
        let service = rig.conversions()
        let report = try rig.dir.file("in/report.csv", "a,b,c")
        let inner = try rig.dir.file("other/Photos/a.txt", "a picture")
        mark(inner)
        let held = secrets()
        let batch = await service.lockAny([[report, inner.deletingLastPathComponent()]], secrets: held)
        #expect(held.all.allSatisfy { $0.isWiped })
        let snapshot = try #require(await last(of: service))
        #expect(snapshot.batch == batch && snapshot.protect == .lock(nil))
        #expect(snapshot.items.map(\.name) == ["2 items"])
        let output = try #require(snapshot.outputs.first).url
        #expect(output.path == report.deletingLastPathComponent().path + "/2 Files Locked.zip")
        #expect(Publisher.quarantine(of: output) == Self.quarantine, "A file inside the folder has it.")
        let read = try SystemLibarchive.read(output, password: password)
        #expect(read["report.csv"] == Data("a,b,c".utf8) && read["Photos/a.txt"] == Data("a picture".utf8))
        #expect(BatchPresentation.make(snapshot).title == "Locked with AES-256")
        #expect(try hidden(report.deletingLastPathComponent()).isEmpty)
        #expect(FileManager.default.fileExists(atPath: report.path))
    }

    /// The staging cannot be removed after the ZIP is published: the card says so, and where it is.
    @Test func whatLockLeavesBehindIsTold() async throws {
        let rig = try await ArchiveWorkerRig()
        let worker = WorkerSelection(workerBundle: rig.dir.url, verify: { _ in }, connection: rig.connection)
        let publisher = Publisher(
            namer: OutputNamer(), registry: .standard,
            stamp: { url throws(JobError) in
                let folder = url.deletingLastPathComponent()
                let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
                for name in names where name.hasPrefix(".zivlet-") && !name.hasSuffix(".out") {
                    _ = try? StuckFolder(in: folder.appending(path: name))
                }
                return try FileStamp.readPublished(url)
            })
        let service = ConversionService(
            scheduler: JobScheduler(engines: [], records: nil), worker: worker,
            locker: LockService(selection: worker, publisher: publisher, records: nil))
        let file = try rig.dir.file("in/a.txt", "x")
        await service.lockAny([[file]], secrets: secrets())
        let snapshot = try #require(await last(of: service))
        let hidden = try #require(try hidden(file.deletingLastPathComponent()).first)
        let folder = file.deletingLastPathComponent().appending(path: hidden)
        defer {
            let stuck = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            for name in stuck { try? StuckFolder(at: folder.appending(path: name)).release() }
        }
        #expect(snapshot.outputs.count == 1 && snapshot.items[0].leftBehind?.lastPathComponent == hidden)
        #expect(BatchPresentation.make(snapshot).notes.contains { $0.contains(hidden) })
        #expect(await service.leftBehind().map(\.lastPathComponent) == [hidden])
    }

    /// One that cannot be locked does not stop the others, and Retry gets its items back.
    @Test func oneArchivePerItemFailsOneByOne() async throws {
        let rig = try await ArchiveWorkerRig()
        let service = rig.conversions()
        let (file, empty) = (try rig.dir.file("a.txt", "x"), try rig.dir.folder("empty"))
        let folder = try rig.dir.file("F/b", "y").deletingLastPathComponent()
        let batch = await service.lockAny([[file], [empty], [folder]], secrets: secrets())
        let snapshot = try #require(await last(of: service))
        #expect(snapshot.items.map(\.name) == ["a.txt", "empty", "F"])
        #expect(snapshot.outputs.map(\.url.lastPathComponent) == ["a Locked.zip", "F Locked.zip"])
        #expect(snapshot.failures.map(\.error) == [.unsupportedInput(.nothingToLock)])
        let retry = try #require(await service.protectRetry(batch))
        #expect(retry.archives == [[empty]] && retry.mode == .lock(nil))
        #expect(try hidden(rig.dir.url).isEmpty)
    }

    @Test func aCancelLeavesNothingBehind() async throws {
        let rig = try await ArchiveWorkerRig()
        let service = rig.conversions()
        let file = rig.dir.url.appending(path: "big.bin")
        try Data.noise(40_000_000).write(to: file)
        let held = secrets()
        let locking = Task { await service.lockAny([[file], [file]], secrets: held) }
        var end: BatchSnapshot?
        for await snapshot in service.snapshots {
            if case .running = snapshot.items[0].state { await service.cancel(snapshot.batch) }
            end = snapshot
            if snapshot.isFinished { break }
        }
        _ = await locking.value
        #expect(end?.items.map(\.state) == [.cancelled, .cancelled])
        #expect(held.all.allSatisfy { $0.isWiped })
        #expect(try FileManager.default.contentsOfDirectory(atPath: rig.dir.url.path) == ["big.bin"])
    }

    @Test(arguments: [(LoopbackTransport.CrashRule.onceWhenInputIs("a.txt"), true), (.whenInputIs("a.txt"), false)])
    func aCrashIsTriedOnceMore(rule: LoopbackTransport.CrashRule, succeeds: Bool) async throws {
        let rig = try await ArchiveWorkerRig(crash: rule)
        let service = rig.conversions()
        let file = try rig.dir.file("a.txt", "x")
        await service.lockAny([[file]], secrets: secrets())
        let snapshot = try #require(await last(of: service))
        #expect(snapshot.outputs.count == (succeeds ? 1 : 0))
        #expect(snapshot.failures.map(\.error) == (succeeds ? [] : [.engineCrashedOnInput]))
        #expect(try hidden(rig.dir.url).isEmpty)
    }

    /// After a crash the reaper leaves a staging folder alone while another volume is at its place, so the record must
    /// say which one it is on.
    @Test func itsRecordNamesTheVolume() async throws {
        let rig = try await ArchiveWorkerRig()
        let records = JobRecordStore(directory: rig.dir.url.appending(path: "records"))
        let worker = WorkerSelection(workerBundle: rig.dir.url, verify: { _ in }, connection: rig.connection)
        let file = try rig.dir.file("a.txt", "x")
        let seen = Mutex<[JobRecord]>([])
        let state = await LockService(selection: worker, records: records).lock(
            [file], as: JobID(), in: rig.dir.url, secrets: secrets()
        ) { state in
            if case .running = state { seen.withLock { $0 += records.all() } }
        }
        #expect(state.published != nil && records.all().isEmpty)
        let volume = try #require(VolumeIdentity.of(rig.dir.url))
        #expect(seen.withLock { $0 }.first?.volume == volume)
    }

    @Test func withNoWorkerItSaysSo() async throws {
        let dir = try TempDir()
        let service = ConversionService(scheduler: JobScheduler(engines: [], records: nil))
        let held = secrets()
        let file = try dir.file("a.txt", "x")
        await service.lockAny([[file]], secrets: held)
        #expect(await last(of: service)?.failures.map(\.error) == [.engineMissing(.archive)])
        #expect(held.all.allSatisfy { $0.isWiped })
    }

    @Test func quittingStopsIt() async throws {
        let rig = try await ArchiveWorkerRig()
        let service = rig.conversions()
        let file = rig.dir.url.appending(path: "big.bin")
        try Data.noise(40_000_000).write(to: file)
        let held = secrets()
        let locking = Task { await service.lockAny([[file]], secrets: held) }
        for await snapshot in service.snapshots {
            if case .running = snapshot.items[0].state { break }
            if snapshot.isFinished { break }
        }
        #expect(await service.shutdown(within: .seconds(10)))
        #expect(try FileManager.default.contentsOfDirectory(atPath: rig.dir.url.path) == ["big.bin"])
        _ = await locking.value
    }
}
