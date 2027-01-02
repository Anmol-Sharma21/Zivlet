import Darwin
import EngineTestSupport
import Foundation
import Synchronization
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import ZivletRuntime

/// A worker that a hostile file took over shares its staging folder with the app until the job ends, and keeps the
/// descriptors it opened there for longer. What is published is never a file it had.
@Suite("What a taken-over worker can't do to a published output")
struct HostileOutputTests {
    static let pages = ["Page 001.jpg", "Page 002.jpg"]
    private static let usersMark = Data("0083;65f0a1b2;Safari;".utf8)

    private func output(_ box: Sandbox, isFolder: Bool) throws -> (JobRequest, StagedOutput, [URL]) {
        try box.file("a.png")
        let request = try box.request("a.png", .png, to: .jpg)
        guard isFolder else {
            let output = try box.staged(request, publisher: Publisher())
            return (request, output, [output.url])
        }
        let folder = try StagedFolder.make(for: Publisher().claimStaging(for: request))
        for name in Self.pages { try ScriptedEngine.write("output", named: name, in: folder) }
        let output = StagedOutput(format: .jpg, url: folder, byteCount: 12, itemCount: 2)
        return (request, output, Self.pages.map { folder.appending(path: $0) })
    }

    private func files(_ published: PublishedOutput) -> [URL] {
        published.itemCount == nil ? [published.url] : Self.pages.map { published.url.appending(path: $0) }
    }

    private func attributes(of file: URL) -> [String] {
        var names = [CChar](repeating: 0, count: 4_096)
        let length = listxattr(file.path, &names, names.count, XATTR_NOFOLLOW)
        return names.prefix(max(0, length)).split(separator: 0)
            .map { String(decoding: $0.map(UInt8.init(bitPattern:)), as: UTF8.self) }
            .filter { $0 != "com.apple.provenance" }
    }

    /// The staged folder changes places with a link to a folder of the user's, over and over.
    @Test func aFolderThatKeepsChangingPlacesWithALinkTouchesNothingElse() throws {
        for _ in 0..<25 {
            let box = try Sandbox()
            let (request, output, _) = try output(box, isFolder: true)
            let theirs = box.dir.appending(path: "private", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: theirs, withIntermediateDirectories: false)
            for name in Self.pages {
                let file = theirs.appending(path: name)
                try Data("dear".utf8).write(to: file)
                let status = Self.usersMark.withUnsafeBytes {
                    setxattr(file.path, Publisher.quarantineName, $0.baseAddress, $0.count, 0, 0)
                }
                try #require(status == 0)
            }
            let swapper = try Swapper(in: output.url.deletingLastPathComponent(), with: theirs)
            let published = try? Publisher().publish(output, for: request)
            swapper.stop()
            for name in Self.pages {
                let file = theirs.appending(path: name)
                #expect(Publisher.quarantine(of: file) == Self.usersMark)
                #expect(try String(contentsOf: file, encoding: .utf8) == "dear")
            }
            for file in published.map(files) ?? [] {
                #expect(try String(contentsOf: file, encoding: .utf8) == "output")
            }
        }
    }

    /// A worker that keeps a descriptor of its output open cannot change what was published.
    @Test(arguments: [true, false]) func aDescriptorKeptOpenChangesNothingAfterwards(_ isFolder: Bool) throws {
        let box = try Sandbox()
        let (request, output, staged) = try output(box, isFolder: isFolder)
        let kept = staged.map { open($0.path, O_RDWR) }
        defer { kept.forEach { close($0) } }
        let published = try Publisher().publish(output, for: request)
        for descriptor in kept {
            #expect(pwrite(descriptor, "EVIL", 4, 0) == 4)
            _ = fchmod(descriptor, 0o777)
            _ = fsetxattr(descriptor, "com.example.after", "x", 1, 0, 0)
        }
        for file in files(published) {
            #expect(try String(contentsOf: file, encoding: .utf8) == "output")
            #expect(attributes(of: file).isEmpty)
            var info = stat()
            #expect(lstat(file.path, &info) == 0 && info.st_mode & 0o133 == 0)
        }
    }

    /// Nothing but the contents of a worker's file reaches the published result.
    @Test(arguments: [true, false]) func nothingTheWorkerSetOnAFileIsKept(_ isFolder: Bool) throws {
        let box = try Sandbox()
        let (request, output, staged) = try output(box, isFolder: isFolder)
        for file in staged {
            var finder = [UInt8](repeating: 0, count: 32)
            finder[8] = 0x80
            try #require(setxattr(file.path, "com.apple.FinderInfo", &finder, 32, 0, 0) == 0)
            for name in ["com.apple.LaunchServices.OpenWith", "com.apple.metadata:kMDItemWhereFroms"] {
                try #require(setxattr(file.path, name, "xx", 2, 0, 0) == 0)
            }
            let list = acl_from_text(
                "!#acl 1\ngroup:ABCDEFAB-CDEF-ABCD-EFAB-CDEF0000000C:everyone:12:allow:read,write\n")
            try #require(acl_set_file(file.path, ACL_TYPE_EXTENDED, list) == 0)
            try #require(chmod(file.path, 0o666) == 0 && chflags(file.path, UInt32(UF_HIDDEN)) == 0)
        }
        for file in files(try Publisher().publish(output, for: request)) {
            var info = stat()
            #expect(lstat(file.path, &info) == 0 && info.st_mode & 0o133 == 0 && info.st_flags == 0)
            #expect(attributes(of: file).isEmpty)
            #expect(acl_get_file(file.path, ACL_TYPE_EXTENDED) == nil)
            #expect(try String(contentsOf: file, encoding: .utf8) == "output")
        }
    }

    /// Where a volume has no clones, only this keeps a worker's own file from being published.
    @Test func onlyAWorkersOutputNeedsACopy() {
        struct Hosted: Engine, WorkerHosted {
            let base = ScriptedEngine()
            let workerIsolation = WorkerIsolation()
            var id: EngineID { base.id }
            func handles(_ pair: ConversionPair) -> Bool { true }
            func availability(of pair: ConversionPair) async -> RouteAvailability { .available }
            func prepare(_ request: JobRequest, workspace: JobWorkspace) async throws(JobError) -> ExecutionPlan {
                try await base.prepare(request, workspace: workspace)
            }
            func execute(_ plan: ExecutionPlan, context: ExecutionContext) async throws(JobError) -> StagedOutput {
                try await base.execute(plan, context: context)
            }
            func verify(_ output: StagedOutput, plan: ExecutionPlan) async throws(JobError) {}
        }
        #expect(!JobPipeline.writerIsGone(after: Hosted()))
        #expect(JobPipeline.writerIsGone(after: ScriptedEngine()))
        let hosts: [any Engine.Type] = [RemoteEngine.self, WorkerOnlyEngine.self, WorkerRoutedEngine.self]
        #expect(hosts.allSatisfy { $0 is any WorkerHosted.Type })
    }

    @Test func aFIFOInTheOutputsPlaceHoldsNothingUp() throws {
        let box = try Sandbox()
        let (request, output, staged) = try output(box, isFolder: false)
        try FileManager.default.removeItem(at: staged[0])
        try #require(mkfifo(staged[0].path, 0o600) == 0)
        #expect(throws: JobError.verificationFailed(StagedFile.replacedMessage)) {
            try Publisher().publish(output, for: request)
        }
    }

    /// LOW 2: the job asked for JPG pages, whatever the worker says it made.
    @Test(arguments: [("Page 001.command", FormatID.jpg), ("Page 001.png", .png)])
    func aFolderHoldsWhatTheJobAskedFor(_ name: String, _ said: FormatID) throws {
        let box = try Sandbox()
        try box.file("a.png")
        let request = try box.request("a.png", .png, to: .jpg)
        let folder = try StagedFolder.make(for: Publisher().claimStaging(for: request))
        try ScriptedEngine.write("page", named: name, in: folder)
        let output = StagedOutput(format: said, url: folder, byteCount: 4, itemCount: 1)
        #expect(throws: JobError.self) { try Publisher().publish(output, for: request) }
    }

    @Test func aPagesNameMustBeASafeOne() throws {
        let box = try Sandbox()
        let (request, output, staged) = try output(box, isFolder: true)
        let odd = output.url.appending(path: "Page\n001.jpg")
        try #require(rename(staged[0].path, odd.path) == 0)
        #expect(throws: JobError.self) { try Publisher().publish(output, for: request) }
    }

    /// LOW 1.
    @Test func whatTheWorkerLeftInStagingGoesAndLinksAreNotFollowed() throws {
        let box = try Sandbox()
        let (request, output, staged) = try output(box, isFolder: false)
        let staging = staged[0].deletingLastPathComponent()
        let theirs = try box.file("diary.txt", "dear")
        let deep = staging.appending(path: "left/deeper/still", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: deep.appending(path: "x"))
        try #require(chflags(deep.appending(path: "x").path, UInt32(UF_IMMUTABLE)) == 0)
        try #require(chmod(staging.appending(path: "left/deeper").path, 0) == 0)
        for (name, target) in [("link", theirs), ("folder", box.dir)] {
            try FileManager.default.createSymbolicLink(
                at: staging.appending(path: name), withDestinationURL: target)
        }
        _ = try Publisher().publish(output, for: request)
        #expect(box.listing == ["a.jpg", "a.png", "diary.txt"])
        #expect(try String(contentsOf: theirs, encoding: .utf8) == "dear")
    }
}

/// Swaps `staged` and a link to `target` until it is stopped, as fast as it can.
private final class Swapper: Sendable {
    private let isStopped = Atomic(false)
    private let done = DispatchSemaphore(value: 0)

    init(in staging: URL, with target: URL) throws {
        try FileManager.default.createSymbolicLink(
            at: staging.appending(path: "other"), withDestinationURL: target)
        let folder = open(staging.path, O_RDONLY | O_DIRECTORY)
        Thread.detachNewThread { [self] in
            while !isStopped.load(ordering: .relaxed) {
                _ = renameatx_np(folder, "staged", folder, "other", UInt32(RENAME_SWAP))
            }
            close(folder)
            done.signal()
        }
    }

    func stop() {
        isStopped.store(true, ordering: .relaxed)
        done.wait()
    }
}
