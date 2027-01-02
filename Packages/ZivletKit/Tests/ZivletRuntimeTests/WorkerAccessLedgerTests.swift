import EngineTestSupport
import Foundation
import Testing
import ZivletCore
import ZivletEngineKit
import ZivletIPC

@testable import ZivletRuntime

/// One Office job as the app starts it, and what a worker may answer.
struct LedgerRig {
    let ledger = WorkerAccessLedger()
    let input = URL(filePath: "/private/tmp/zl/in/Report.docx")
    let request: JobRequest
    let workspace: JobWorkspace

    init(destination: URL = URL(filePath: "/private/tmp/zl/out")) throws {
        request = try JobRequest(
            input: InputItem(url: input, format: .docx, byteCount: 1),
            operation: .protect(ProtectSpec(mode: .lock(nil))), destination: destination)
        workspace = JobWorkspace(
            job: request.id, stagedFile: destination.appending(path: ".zivlet-\(request.id)/staged.docx"))
    }

    var prepare: WorkerRequest { .prepare(request, workspace) }

    func plan(reading source: URL? = nil, staged: URL? = nil) throws -> ExecutionPlan {
        try ExecutionPlan(
            engine: .office, stages: [.office(OfficeStage(source: source ?? input, mode: .lock, input: .plain))],
            stageWeights: [1], lanes: [.cpu], outputFormat: .docx, stagedFile: staged ?? workspace.stagedFile)
    }

    func output(_ path: String) -> StagedOutput { StagedOutput(format: .docx, url: URL(filePath: path), byteCount: 1) }
}

@Suite("What each request gives the worker, and what the worker can't ask for")
struct WorkerAccessLedgerTests {
    private static let secret = URL(filePath: "/private/tmp/zl/home/secret.docx")

    @Test func aJobsStepsGetItsInputsAndItsFolder() throws {
        let rig = try LedgerRig()
        #expect(
            try rig.ledger.access(for: rig.prepare)
                == RequestAccess(reads: [rig.input], stagedFile: rig.workspace.stagedFile, keepsInput: true))
        let plan = try rig.plan()
        let needed = RequestAccess(reads: [rig.input], stagedFile: rig.workspace.stagedFile, keepsInput: true)
        #expect(try rig.ledger.access(for: .execute(rig.request.id, plan, outputByteLimit: nil)) == needed)
        #expect(try rig.ledger.access(for: .verify(rig.output(rig.workspace.stagedFile.path), plan)) == needed)
    }

    @Test func aPlanThatNamesAnotherFileIsRefusedWhenItComesAndWhenItIsRun() throws {
        let rig = try LedgerRig()
        _ = try rig.ledger.access(for: rig.prepare)
        let plan = try rig.plan(reading: Self.secret)
        #expect(throws: WorkerAccessLedger.foreignFiles) { try rig.ledger.check(.planned(plan), to: rig.prepare) }
        #expect(throws: WorkerAccessLedger.foreignFiles) {
            try rig.ledger.access(for: .execute(rig.request.id, plan, outputByteLimit: nil))
        }
        try rig.ledger.check(.planned(try rig.plan()), to: rig.prepare)
    }

    @Test func aPlanThatStagesInAnotherFolderIsRefused() throws {
        let (rig, other) = (try LedgerRig(), try LedgerRig())
        _ = try rig.ledger.access(for: rig.prepare)
        let plan = try rig.plan(staged: other.workspace.stagedFile)
        #expect(throws: WorkerAccessLedger.foreignFiles) { try rig.ledger.check(.planned(plan), to: rig.prepare) }
        #expect(throws: WorkerAccessLedger.foreignFiles) {
            try rig.ledger.access(for: .execute(rig.request.id, plan, outputByteLimit: nil))
        }
    }

    @Test func anotherJobsInputIsNotThisJobs() throws {
        let rig = try LedgerRig()
        let item = try InputItem(url: Self.secret, format: .docx, byteCount: 1)
        let other = try JobRequest(
            input: item, operation: .protect(ProtectSpec(mode: .lock(nil))), destination: rig.request.destination)
        let folder = JobWorkspace(
            job: other.id, stagedFile: URL(filePath: "/private/tmp/zl/out/.zivlet-\(other.id)/staged.docx"))
        _ = try rig.ledger.access(for: rig.prepare)
        _ = try rig.ledger.access(for: .prepare(other, folder))
        #expect(throws: WorkerAccessLedger.foreignFiles) {
            try rig.ledger.access(for: .execute(rig.request.id, rig.plan(reading: Self.secret), outputByteLimit: nil))
        }
    }

    @Test(arguments: [
        "/private/tmp/zl/home/staged.docx", "/private/tmp/zl/out/.zivlet-other/staged.docx",
        "/private/tmp/zl/out/staged.docx",
    ])
    func anOutputOutsideTheJobsFolderIsRefused(_ path: String) throws {
        let rig = try LedgerRig()
        _ = try rig.ledger.access(for: rig.prepare)
        let plan = try rig.plan()
        #expect(throws: WorkerAccessLedger.foreignFiles) {
            try rig.ledger.check(
                .staged(rig.output(path)), to: .execute(rig.request.id, plan, outputByteLimit: nil))
        }
        #expect(throws: WorkerAccessLedger.foreignFiles) {
            try rig.ledger.access(for: .verify(rig.output(path), plan))
        }
    }

    @Test func anotherFileInTheJobsFolderIsNotItsOutput() throws {
        let rig = try LedgerRig()
        let folder = rig.workspace.stagedFile.deletingLastPathComponent().path
        #expect(throws: WorkerAccessLedger.foreignFiles) {
            try rig.ledger.check(
                .staged(rig.output(folder + "/other.docx")),
                to: .execute(rig.request.id, rig.plan(), outputByteLimit: nil))
        }
        try rig.ledger.check(
            .staged(rig.output(folder + "/staged")), to: .execute(rig.request.id, rig.plan(), outputByteLimit: nil))
    }

    @Test func questionsGiveTheirOwnFilesAndControlMessagesGiveNone() throws {
        let ledger = WorkerAccessLedger()
        #expect(try ledger.access(for: .inspectPDFs([Self.secret])) == RequestAccess(reads: [Self.secret]))
        #expect(try ledger.access(for: .inspectOffice([Self.secret])) == RequestAccess(reads: [Self.secret]))
        #expect(
            try ledger.access(for: .readCodes(CodeJob(inputs: [Self.secret], pageLimit: 1)))
                == RequestAccess(reads: [Self.secret]))
        for request in [WorkerRequest.ping, .capabilities, .cancel(JobID()), .textCapabilities] {
            #expect(try ledger.access(for: request) == .none)
        }
    }

    @Test func aBigBatchKeepsEveryJobWhoseFolderIsThere() throws {
        let box = try Sandbox()
        let waiting = try LedgerRig(destination: box.dir)
        try FileManager.default.createDirectory(
            at: waiting.workspace.stagedFile.deletingLastPathComponent(), withIntermediateDirectories: false)
        let gone = try LedgerRig()
        for rig in [waiting, gone] { _ = try rig.ledger.access(for: rig.prepare) }
        for _ in 0...WorkerAccessLedger.crowd {
            let other = try LedgerRig().prepare
            for rig in [waiting, gone] { _ = try rig.ledger.access(for: other) }
        }
        let step = { (rig: LedgerRig) throws -> WorkerRequest in
            .execute(rig.request.id, try rig.plan(), outputByteLimit: nil)
        }
        _ = try waiting.ledger.access(for: step(waiting))
        #expect(throws: WorkerAccessLedger.foreignFiles) { try gone.ledger.access(for: step(gone)) }
    }
}
