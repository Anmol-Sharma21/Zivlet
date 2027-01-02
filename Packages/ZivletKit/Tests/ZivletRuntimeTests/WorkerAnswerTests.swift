import EngineTestSupport
import Foundation
import Testing
import ZivletCore
import ZivletEngineKit
import ZivletIPC

@testable import ZivletRuntime

/// What the app believes of a worker's answer: a malformed one ends the job and never reaches the HUD.
@Suite("A worker's answer is checked before the app shows it")
struct WorkerAnswerTests {
    /// Answers every request with the same reply.
    private struct FixedTransport: WorkerTransport {
        let reply: WorkerReply

        private struct Channel: WorkerChannel {
            let reply: WorkerReply
            func send(_ request: WorkerRequest) async throws(JobError) -> WorkerReply { reply }
            func close() {}
        }

        func open(
            onEvent: @escaping @Sendable (WorkerEvent) -> Void, onClosed: @escaping @Sendable () -> Void
        ) throws(JobError) -> any WorkerChannel { Channel(reply: reply) }
    }

    private static let staged = URL(fileURLWithPath: "/private/tmp/out/.zivlet-1/staged")

    private func found(_ notes: [PlanNote], itemCount: Int? = 20) async throws -> Result<StagedOutput, JobError> {
        let output = StagedOutput(
            format: .pdf, url: Self.staged, byteCount: 9, foundNotes: notes, itemCount: itemCount)
        let connection = WorkerConnection(transport: FixedTransport(reply: .staged(output)))
        let plan = try ScriptedEngine.plan(staged: Self.staged)
        return await outcome { () throws(JobError) in
            try await connection.execute(plan, job: JobID(), context: .init())
        }
    }

    private func planned(_ notes: [PlanNote]) async throws -> Result<ExecutionPlan, JobError> {
        let plan = try ExecutionPlan(
            engine: .pdf, stages: [.ffmpeg(FFmpegStage(argv: ["x"], expectedDurationMicros: nil))],
            stageWeights: [1], lanes: [.cpu], outputFormat: .pdf, stagedFile: Self.staged, notes: notes)
        let connection = WorkerConnection(transport: FixedTransport(reply: .planned(plan)))
        let item = try InputItem(url: URL(fileURLWithPath: "/private/tmp/in/a.png"), format: .png, byteCount: 1)
        let request = try JobRequest(
            input: item, operation: .convert(.pdf), destination: URL(fileURLWithPath: "/private/tmp/out"))
        do {
            return .success(
                try await connection.prepare(request, workspace: JobWorkspace(job: request.id, stagedFile: Self.staged))
            )
        } catch { return .failure(error) }
    }

    @Test(arguments: [
        ([PlanNote](), Int?.none), ([], 3), ([.partsHoldMore(parts: [20], count: 1)], 20),
        ([.partsHoldMore(parts: [1, 2], count: 2)], 2), ([.partsHoldMore(parts: [2, 5, 9], count: 12)], 20),
        ([.partsHoldMore(parts: [4], count: 2)], 20),
    ])
    func aWellFormedFindingIsKept(_ notes: [PlanNote], _ items: Int?) async throws {
        #expect(try await found(notes, itemCount: items).get().foundNotes == notes)
    }

    @Test(arguments: [
        PlanNote.partsHoldMore(parts: [], count: 2), .partsHoldMore(parts: [], count: 0),
        .partsHoldMore(parts: [], count: -1), .partsHoldMore(parts: [1, 2], count: 1),
        .partsHoldMore(parts: [1, 2, 3, 4], count: 4), .partsHoldMore(parts: [0], count: 1),
        .partsHoldMore(parts: [21], count: 1), .partsHoldMore(parts: [.max], count: 1),
        .partsHoldMore(parts: [3, 3], count: 2), .partsHoldMore(parts: [3, 2], count: 2),
        .partsHoldMore(parts: [1], count: 21), .partsHoldMore(parts: [1], count: .max),
        .tagsNotKept, .sniffed(.png), .longGIF(seconds: 90), .passwordRemoved,
    ])
    func aMalformedFindingEndsTheJob(_ note: PlanNote) async throws {
        let refused = JobError.internalInvariant("The worker answered execute with notes it cannot have found.")
        #expect(try await found([note]) == .failure(refused))
    }

    @Test func aFindingComesOnceAndOnlyWithParts() async throws {
        let note = PlanNote.partsHoldMore(parts: [1], count: 1)
        let refused = JobError.internalInvariant("The worker answered execute with notes it cannot have found.")
        #expect(try await found([note, note]) == .failure(refused))
        #expect(try await found([note, .partsHoldMore(parts: [2], count: 1)]) == .failure(refused))
        #expect(try await found([note], itemCount: nil) == .failure(refused))
        #expect(try await found([note], itemCount: -4) == .failure(refused))
    }

    @Test func aPlanHoldsEachKindOfNoteOnceAndNoFinding() async throws {
        let refused = JobError.internalInvariant("The worker answered prepare with notes no plan has.")
        #expect(try await planned([.tagsNotKept, .signaturesBroken]).get().notes == [.tagsNotKept, .signaturesBroken])
        for notes: [PlanNote] in [
            [.partsHoldMore(parts: [1], count: 1)], [.tagsNotKept, .tagsNotKept],
            [.longGIF(seconds: 61), .longGIF(seconds: 62)],
        ] {
            #expect(try await planned(notes) == .failure(refused))
        }
    }
}
