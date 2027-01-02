import Foundation
import OfficeTestSupport
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import EngineOfficeCrypto

/// Jobs whose files are on a volume that knows no owners: a FAT disk image.
@Suite("Office files on a volume without owners", .serialized)
struct AwayVolumeTests {
    private let dir: TempDir
    private let mount: URL
    private let engine = OfficeEngine(parameters: Agile.fast)
    private let package = OOXMLFixtures.docx.package(.small)

    init() throws {
        dir = try TempDir(prefix: "zivlet-office-fat")
        mount = dir.url.appending(path: "mnt")
    }

    /// Fails where this Mac cannot make a disk image: a test that checked nothing must not look like one that passed.
    private func onFAT(_ body: () async throws -> Void) async throws {
        try #require(
            DiskImage.attachFAT(image: dir.url.appending(path: "fat.dmg"), mount: mount), "no FAT disk image was made")
        defer { DiskImage.detach(mount) }
        try await body()
    }

    /// What is kept for a job in the user's own temporary folder.
    private func kept(for job: JobID) throws -> [String] {
        let folder = PrivateInput.awayFolder(for: mount.appending(path: ".zivlet-\(job)/staged.docx"))
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        #expect(try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int == 0o700)
        return try FileManager.default.contentsOfDirectory(atPath: folder.path)
    }

    private func plan(_ job: JobID) async throws -> ExecutionPlan {
        let source = mount.appending(path: "Report.docx")
        try package.write(to: source)
        let folder = mount.appending(path: ".zivlet-\(job)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let staged = folder.appending(path: "staged.docx")
        try Data().write(to: staged)
        let request = try JobRequest(
            id: job, input: InputItem(url: source, format: .docx, byteCount: 1),
            operation: .protect(ProtectSpec(mode: .lock(nil))), destination: mount)
        return try await engine.prepare(request, workspace: JobWorkspace(job: job, stagedFile: staged))
    }

    private func stagingFiles(_ plan: ExecutionPlan) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: plan.stagedFile.deletingLastPathComponent().path)
            .filter { !$0.hasPrefix("._") }
    }

    @Test func theCopyIsKeptOnTheBootVolume() async throws {
        try await onFAT {
            let job = JobID()
            let plan = try await plan(job)
            let secrets = JobSecrets(newUser: newPassword())
            let output = try await engine.execute(plan, context: ExecutionContext(), secrets: secrets)
            #expect(try stagingFiles(plan) == ["staged.docx"])
            #expect(try kept(for: job).count == 1)
            try await engine.verify(output, plan: plan, secrets: secrets)
            #expect(try stagingFiles(plan) == ["staged.docx"])
            #expect(try kept(for: job).isEmpty)
        }
    }

    @Test func aBootVolumeWithoutRoomIsSaidToBeFull() async throws {
        try await onFAT {
            let job = JobID()
            let staged = try await plan(job).stagedFile
            #expect(throws: JobError.diskFull) { try PrivateInput.claim(for: staged, byteCount: .max / 2) }
            #expect(try kept(for: job).isEmpty)
        }
    }

    @Test func aFailedJobLeavesNoCopyThere() async throws {
        try await onFAT {
            let job = JobID()
            let plan = try await plan(job)
            await #expect(throws: JobError.self) {
                try await engine.execute(plan, context: ExecutionContext(), secrets: nil)
            }
            #expect(try kept(for: job).isEmpty && stagingFiles(plan) == ["staged.docx"])
        }
    }

    /// FAT keeps times in steps of two seconds, so a file rewritten at once with as many bytes looks the same.
    @Test func aRewriteTheTimesDoNotShowIsRefused() async throws {
        try await onFAT {
            let source = mount.appending(path: "Large.docx")
            let size = 3_000_000
            try Data(repeating: 1, count: size).write(to: source)
            let handle = try FileHandle(forWritingTo: source)
            defer { try? handle.close() }
            var looks = 0
            let rewriteAtTheSecondLook = {
                looks += 1
                if looks == 2 {
                    try? handle.seek(toOffset: 0)
                    try? handle.write(contentsOf: Data(repeating: 2, count: size))
                }
                return false
            }
            let target = dir.url.appending(path: ".staged.docx-input")
            #expect(throws: CFBError.unreadable) {
                try PrivateFile.copy(of: source, to: target, limit: size, isCancelled: rewriteAtTheSecondLook)
            }
            #expect(!FileManager.default.fileExists(atPath: target.path))
        }
    }
}
