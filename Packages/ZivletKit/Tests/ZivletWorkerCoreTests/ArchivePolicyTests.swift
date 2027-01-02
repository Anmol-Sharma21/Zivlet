import ArchiveTestSupport
import Darwin
import Foundation
import TestSupport
import Testing
import WorkerTestSupport
import ZivletCore
import ZivletEngineKit
import ZivletRuntime

@testable import ZivletWorkerCore

/// No password leaks from real ZIP jobs in the loopback worker, as `ProtectPolicyTests` does for PDFs: after a lock, an
/// unlock, a change, a conversion, a wrong attempt and a cancelled job, no password is in a log line, a file or its
/// name, or this process's command line, and every secret reads zero.
@Suite("No password left behind by real ZIP jobs")
struct ArchivePolicyTests {
    @Test func everyKindOfJobLeavesNoTrace() async throws {
        let start = Date()
        let rig = try await ArchiveWorkerRig()
        let passwords = (0..<5).map { _ in "zv-policy-" + UUID().uuidString }
        let (first, second, wrong) = (passwords[0], passwords[1], passwords[2])
        var given: [JobSecret] = []
        func secret(_ text: String) -> JobSecret {
            let made = JobSecret(utf8: text)
            given.append(made)
            return made
        }
        func job(_ source: URL, _ mode: ProtectSpec.Mode, _ cipher: ZipCipher = .aes256) throws -> JobRequest {
            try rig.request(source, .zip, .protect(ProtectSpec(mode: mode, cipher: cipher)))
        }
        let source = try ArchiveWriter.write(
            .zip, [.file("a.txt", "contents"), .folder("d")], to: rig.dir.url.appending(path: "Policy.zip"))

        let locked = await rig.run(try job(source, .lock(nil)), JobSecrets(newUser: secret(first)))
        let lockedURL = try #require(locked.publishedURL, "\(locked)")
        let changed = await rig.run(
            try job(lockedURL, .changePassword), JobSecrets(input: secret(first), newUser: secret(second)))
        let changedURL = try #require(changed.publishedURL, "\(changed)")
        #expect(
            await rig.run(try job(changedURL, .unlock), JobSecrets(input: secret(wrong))) == .failed(.wrongPassword))
        #expect(await rig.run(try job(changedURL, .unlock), JobSecrets(input: secret(second))).publishedURL != nil)
        let convert = try rig.request(changedURL, .zip, .convert(.tar))
        #expect(await rig.run(convert, JobSecrets(input: secret(second))).publishedURL != nil)
        let weak = await rig.run(
            try job(source, .lock(nil), .zipCryptoWeak), JobSecrets(newUser: secret(passwords[3])))
        #expect(weak.publishedURL != nil)
        try await cancelled(rig, try job(source, .lock(nil)), secret(passwords[4]))

        let history = UndoHistory(store: UndoStore(file: rig.dir.url.appending(path: "undo.json")))
        await history.record(BatchID(), outputs: [locked, changed].compactMap(\.published))
        let lines = try LeakProbe.logLines(since: start)
        let command = try #require(LeakProbe.commandLine(of: getpid()))
        for password in passwords {
            let needle = Array(password.utf8)
            #expect(!LeakProbe.contains(needle, in: lines), "log")
            #expect(LeakProbe.leaks(needle, under: rig.dir.url).isEmpty, "files")
            #expect(!LeakProbe.contains(needle, in: command), "command line")
        }
        #expect(given.allSatisfy { $0.isWiped })
    }

    private func cancelled(_ rig: ArchiveWorkerRig, _ request: JobRequest, _ secret: JobSecret) async throws {
        let batch = await rig.scheduler.submit(
            [request], secrets: BatchSecrets.shared(JobSecrets(newUser: secret), for: [request.id]))
        await rig.scheduler.cancel(batch: batch)
        await rig.scheduler.waitUntilIdle()
        let staging = try FileManager.default.contentsOfDirectory(atPath: rig.dir.url.path)
            .filter { $0.hasPrefix(JobWorkspace.stagingFolderPrefix) }
        #expect(staging.isEmpty)
    }
}
