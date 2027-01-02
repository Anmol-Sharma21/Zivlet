import EngineTestSupport
import Foundation
import PDFKit
import Synchronization
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import EnginePDF

/// Fit under a size in the engine.
@Suite("Compress fits a PDF under a size or says how near it got")
struct CompressFitTests {
    private func size(_ source: URL, _ level: CompressLevel) async throws -> Int64 {
        try await PDFToolRig().run(.compress(level), source).output.byteCount
    }

    @Test func theResultIsNoBiggerThanTheTarget() async throws {
        let rig = try PDFToolRig()
        let source = try PDFFixtures.photos(in: rig.dir.url)
        let balanced = try await size(source, .balanced)
        // Quartz writes dates and IDs, so the size of the same PDF differs by a few bytes from run to run.
        let slack: Int64 = 500
        let target = balanced + slack
        let output = try await rig.run(.compress(.fitUnder(bytes: target)), source).output
        #expect(output.byteCount <= target && output.byteCount > balanced - slack)
        #expect(PDFDocument(url: output.url)?.page(at: 1)?.string?.contains("Zivlet test page 2") == true)
        let folder = rig.workspace.stagedFile.deletingLastPathComponent()
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["staged.pdf"])
    }

    @Test func aTargetThatCannotBeReachedNamesTheSmallestSize() async throws {
        let rig = try PDFToolRig()
        let source = try PDFFixtures.photos(in: rig.dir.url)
        let error = try await rig.refusal(.compress(.fitUnder(bytes: 1_000)), source)
        let strong = try await size(source, .strong)
        guard case .fitUnreachable(target: 1_000, let smallest) = error else {
            Issue.record("\(String(describing: error))")
            return
        }
        #expect(smallest > 1_000 && smallest < strong)
        #expect(try rig.leftovers().isEmpty)
    }

    /// Redrawing it would only cost quality.
    @Test(arguments: [0, 1_000] as [Int64])
    func aFileThatFitsAlreadyIsLeftAsItIs(room: Int64) async throws {
        let rig = try PDFToolRig()
        let source = try PDFFixtures.photos(in: rig.dir.url)
        let target = PDFEngine.size(of: source) + room
        #expect(try await rig.refusal(.compress(.fitUnder(bytes: target)), source) == .alreadyOptimal)
        #expect(try rig.leftovers().isEmpty)
    }

    @Test func aLockedFileFitsAndStaysLocked() async throws {
        let rig = try PDFToolRig()
        let (user, owner) = (randomPassword("user"), randomPassword("owner"))
        let source = try PDFFixtures.photos(in: rig.dir.url, user: user, owner: owner)
        let secrets = JobSecrets(input: JobSecret(utf8: user))
        let output = try await rig.run(.compress(.fitUnder(bytes: 2_500_000)), source, secrets).output
        #expect(output.byteCount <= 2_500_000)
        #expect(try PDFInspector.inspect(output.url, password: JobSecret(utf8: user)).matched == .user)
    }

    @Test func aCancelBetweenTwoPassesLeavesNothing() async throws {
        let rig = try PDFToolRig()
        let source = try PDFFixtures.photos(in: rig.dir.url)
        let plan = try await rig.prepare(.compress(.fitUnder(bytes: 1_000)), source)
        let running = Mutex<Task<JobError?, Never>?>(nil)
        let seen = Mutex<[Double]>([])
        let sink = ProgressSink(interval: .zero) { progress in
            seen.withLock { $0.append(progress.fraction ?? -1) }
            running.withLock { $0?.cancel() }
        }
        let started = AsyncStream<Void>.makeStream()
        let task = Task<JobError?, Never> {
            for await _ in started.stream { break }
            do throws(JobError) {
                _ = try await rig.engine.execute(plan, context: ExecutionContext(progress: sink))
                return nil
            } catch {
                return error
            }
        }
        running.withLock { $0 = task }
        started.continuation.yield()

        #expect(await task.value == .cancelled)
        #expect(seen.withLock { $0 } == [0.25])
        #expect(try rig.leftovers().isEmpty)
    }
}
