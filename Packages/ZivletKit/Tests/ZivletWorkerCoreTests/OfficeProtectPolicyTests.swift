import EngineTestSupport
import Foundation
import OfficeTestSupport
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit
import ZivletRuntime
import os

@testable import ZivletWorkerCore

/// `ProtectPolicyTests` for Office files: after a lock, a change, a wrong attempt, an unlock and a cancelled job, no
/// password is in a log line, a file name or a file in the folder (staging and the undo log included), in UTF-8 or
/// in the UTF-16 Office hashes, and the secrets read zero.
@Suite("No password left behind by Office jobs")
struct OfficeProtectPolicyTests {
    private final class Given {
        private(set) var secrets: [JobSecret] = []

        func secret(_ text: String) -> JobSecret {
            let made = JobSecret(utf8: text)
            secrets.append(made)
            return made
        }
    }

    private static func password() -> String { "zv-policy-" + UUID().uuidString }

    @Test func lockChangeWrongUnlockAndCancelLeaveNoTrace() async throws {
        let start = Date()
        let rig = try await OfficeWorkerRig()
        let given = Given()
        let (first, second, wrong, cancelled) = (Self.password(), Self.password(), Self.password(), Self.password())
        let source = try rig.source(OOXMLFixtures.docx.package(.small), "Policy.docx")

        let locked = try #require(
            await rig.run(try rig.request(source, .lock(nil)), JobSecrets(newUser: given.secret(first))).publishedURL)
        let change = JobSecrets(input: given.secret(first), newUser: given.secret(second))
        let changedState = await rig.run(try rig.request(locked, .changePassword), change)
        let changed = try #require(changedState.publishedURL)
        let refused = await rig.run(try rig.request(changed, .unlock), JobSecrets(input: given.secret(wrong)))
        #expect(refused == .failed(.wrongPassword))
        #expect(try rig.stagingFolders().isEmpty, "after a wrong password")
        let unlocked = await rig.run(try rig.request(changed, .unlock), JobSecrets(input: given.secret(second)))
        #expect(unlocked.publishedURL != nil)
        try await cancelledLock(rig, secret: given.secret(cancelled))

        let history = UndoHistory(store: UndoStore(file: rig.dir.url.appending(path: "undo.json")))
        await history.record(BatchID(), outputs: [changedState].compactMap(\.published))

        let marker = Array(UUID().uuidString.utf8)
        let lines = try Self.planted(marker) { try LeakProbe.logLines(since: start) }
        #expect(LeakProbe.contains(marker, in: lines), "the log was read")
        let defaults = try Self.planted(marker) { try LeakProbe.bytes(of: .standard) }
        #expect(LeakProbe.contains(marker, in: defaults), "the defaults were read")
        for password in [first, second, wrong, cancelled] {
            for needle in [Array(password.utf8), password.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }] {
                #expect(!LeakProbe.contains(needle, in: lines), "log")
                #expect(LeakProbe.leaks(needle, under: rig.dir.url).isEmpty, "files")
                #expect(!LeakProbe.contains(needle, in: defaults), "defaults")
            }
        }
        #expect(given.secrets.count == 6 && given.secrets.allSatisfy(\.isWiped))
    }

    /// What `read` finds with `marker` in the log and in the defaults, so that a probe that reads nothing fails.
    private static func planted<Found>(_ marker: [UInt8], _ read: () throws -> Found) rethrows -> Found {
        let key = "zivlet-policy-control"
        Logger(subsystem: "app.zivlet.Zivlet", category: "app")
            .error("control: \(String(decoding: marker, as: UTF8.self), privacy: .public)")
        UserDefaults.standard.set(Data(marker), forKey: key)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        return try read()
    }

    /// A lock of 38 MB cancelled while it runs: its staging goes, the input's copy with it.
    private func cancelledLock(_ rig: OfficeWorkerRig, secret: JobSecret) async throws {
        let request = try rig.request(rig.source(OOXMLFixtures.docx.package(.large), "Large.docx"), .lock(nil))
        let batch = await rig.scheduler.submit(
            [request], secrets: BatchSecrets.shared(JobSecrets(newUser: secret), for: [request.id]))
        for await event in rig.scheduler.events {
            if case .changed(batch, _, .running) = event { break }
        }
        await rig.scheduler.cancel(batch: batch)
        await rig.scheduler.waitUntilIdle()
        #expect(try rig.stagingFolders().isEmpty, "after a cancel")
        #expect(!FileManager.default.fileExists(atPath: rig.dir.url.appending(path: "Large Locked.docx").path))
        // The user's own file, untouched; the search for the passwords would take minutes in it.
        try FileManager.default.removeItem(at: request.input.url)
    }
}
