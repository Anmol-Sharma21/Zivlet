import EngineTestSupport
import Foundation
import Synchronization
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import EnginePDF

/// A locked PDF is redrawn under a one-off password, and nothing of it may lie unlocked on the disk or stay there.
@Suite("A locked PDF is compressed without ever being unlocked on the disk")
struct CompressLockedTests {
    private let user = randomPassword("user")
    private var secrets: JobSecrets { JobSecrets(input: JobSecret(utf8: user)) }

    private func lockedPhotos(in rig: PDFToolRig) throws -> URL {
        try PDFFixtures.photos(in: rig.dir.url, user: user, owner: user, keyLength: 128)
    }

    private func rig(redrawing redraw: @escaping QuartzCompressor.Redraw) throws -> PDFToolRig {
        var engine = PDFEngine()
        engine.redrawer = redraw
        return try PDFToolRig(engine: engine)
    }

    /// As PDFKit already does with some passwords: it writes the file without any encryption.
    @Test func aRedrawnFileWithoutALockIsRefusedAndRemoved() async throws {
        let rig = try rig { _, _, _, target throws(PDFEngineError) in
            do {
                try PDFFixtures.photos(in: target.deletingLastPathComponent(), name: target.lastPathComponent)
            } catch { throw .internalFailure }
        }
        let refused = try await rig.refusal(.compress(.strong), try lockedPhotos(in: rig), secrets)
        #expect(refused == .verificationFailed(PDFVerifyFailure.encryption.message))
        #expect(try rig.leftovers().isEmpty)
    }

    /// A lock that the empty password opens protects nothing.
    @Test func aRedrawnFileThatNeedsNoPasswordIsRefusedAndRemoved() async throws {
        let rig = try rig { _, _, _, target throws(PDFEngineError) in
            do {
                let folder = target.deletingLastPathComponent()
                let open = try PDFFixtures.restrictionsOnly(in: folder, owner: randomPassword(), keyLength: 128)
                try FileManager.default.moveItem(at: open, to: target)
            } catch { throw .internalFailure }
        }
        let refused = try await rig.refusal(.compress(.strong), try lockedPhotos(in: rig), secrets)
        #expect(refused == .verificationFailed(PDFVerifyFailure.encryption.message))
        #expect(try rig.leftovers().isEmpty)
    }

    @Test(arguments: [CompressLevel.strong, .fitUnder(bytes: 20_000)])
    func aFailureHalfwayLeavesNothing(level: CompressLevel) async throws {
        let rig = try rig { _, _, _, target throws(PDFEngineError) in
            do { try Data("half a file".utf8).write(to: target) } catch { throw .internalFailure }
            throw .internalFailure
        }
        let refused = try await rig.refusal(.compress(level), try lockedPhotos(in: rig), secrets)
        #expect(refused == PDFEngine.jobError(.internalFailure))
        #expect(try rig.leftovers().isEmpty)
    }

    /// Cancelled while the redrawn file lies in the staging folder.
    @Test(arguments: [CompressLevel.strong, .fitUnder(bytes: 20_000)])
    func aCancelHalfwayLeavesNothing(level: CompressLevel) async throws {
        let running = Mutex<Task<JobError?, any Error>?>(nil)
        let seen = Mutex<[String]>([])
        let rig = try rig { source, password, setting, target throws(PDFEngineError) in
            try QuartzCompressor.write(source, password: password, setting, to: target)
            let folder = target.deletingLastPathComponent().path
            seen.withLock { $0 = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] }
            running.withLock { $0?.cancel() }
        }
        let source = try lockedPhotos(in: rig)
        let plan = try await rig.prepare(.compress(level), source, secrets)
        let started = AsyncStream<Void>.makeStream()
        let task = Task<JobError?, any Error> {
            for await _ in started.stream { break }
            do throws(JobError) {
                _ = try await rig.engine.execute(plan, context: ExecutionContext(), secrets: secrets)
                return nil
            } catch {
                return error
            }
        }
        running.withLock { $0 = task }
        started.continuation.yield()

        #expect(try await task.value == .cancelled)
        #expect(seen.withLock { $0 }.contains(".staged.pdf-redrawn"))
        #expect(try rig.leftovers().isEmpty)
    }
}
