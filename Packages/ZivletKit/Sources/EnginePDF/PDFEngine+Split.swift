import Foundation
import ZivletCore
import ZivletEngineKit

/// Split. Every part keeps the input's encryption as it is, and taking pages apart needs the
/// assembly permission or the owner password. The parts are all there at the end or none is.
extension PDFEngine {
    func splitPlan(
        _ input: InputItem, _ mode: SplitMode, workspace: JobWorkspace, secrets: JobSecrets?
    ) throws(JobError) -> ExecutionPlan {
        try Self.refuseStrayPasswords(secrets, otherInputs: 0)
        try PDFLimits.check(fileAt: input.url)
        let facts = try openInput(input.url, Self.opening(secrets))
        guard facts.encryption == .none || facts.matched.includesOwner || facts.permissions.contains(.assemble) else {
            throw .permissionNeeded(.assemble, input: 0)
        }
        return try PDFToolPlanner.split(input, mode, facts: facts, stagedFile: workspace.stagedFile)
    }

    func split(_ stage: PDFSplitStage, _ run: Run) throws(JobError) -> StagedOutput {
        try run.checkRoom(for: Self.size(of: stage.source))
        try run.checkCancelled()
        let folder = try StagedFolder.make(replacing: run.staged)
        do throws(JobError) {
            return try writeParts(of: stage, into: folder, run)
        } catch {
            // The shim removed its parts. Should the folder not go either, the runtime's cleanup takes it.
            try? StagedFolder.remove(folder)
            throw error
        }
    }

    private func writeParts(of stage: PDFSplitStage, into folder: URL, _ run: Run) throws(JobError) -> StagedOutput {
        let parts = try stage.parts.map { part throws(JobError) in
            QPDFPagesBridge.Part(pages: part.pages, output: try StagedFolder.item(named: part.name, in: folder))
        }
        var written: Int64 = 0
        var isFull = false
        var holdingMore: [Int] = []
        try withForm(of: Self.opening(run.secrets), opening: stage.source) { form throws(JobError) in
            do throws(JobError) {
                holdingMore = try guarded(inputBytes: Self.work(of: stage)) { () throws(PDFEngineError) in
                    try QPDFPagesBridge.split(
                        .init(url: stage.source, password: form),
                        limits: limits.writing(atMost: run.context.outputByteLimit), into: parts
                    ) {
                        written += Self.size(of: parts[$0 - 1].output)
                        isFull = run.context.outputByteLimit.map { written >= $0 } ?? false
                        run.context.progress.report(Double($0) / Double(parts.count))
                        return !isFull && !run.flag.isCancelled
                    }
                }
            } catch {
                throw isFull ? .diskFull : error
            }
        }
        return StagedOutput(
            format: .pdf, url: folder, byteCount: written, foundNotes: Self.notes(holdingMore: holdingMore),
            itemCount: parts.count)
    }

    private static func notes(holdingMore parts: [Int]) -> [PlanNote] {
        parts.isEmpty ? [] : [.partsHoldMore(parts: Array(parts.prefix(PlanNote.mostPartsNamed)), count: parts.count)]
    }

    /// What the watchdog's budget is counted from: the input, and a little for each file made of it.
    private static func work(of stage: PDFSplitStage) -> Int64 {
        size(of: stage.source) + Int64(stage.parts.count) * bytesOfWorkPerPart
    }

    /// 50 ms of the watchdog's second per 10 MB.
    private static let bytesOfWorkPerPart: Int64 = 500_000

    /// Every part is there and nothing else; each holds its pages and the input's encryption. PDFKit opens the first
    /// and the last one.
    func verify(_ output: StagedOutput, _ stage: PDFSplitStage, _ run: Run) throws(JobError) {
        let found = try StagedFolder.check(output.url)
        guard Set(found.names) == Set(stage.parts.map(\.name)), output.itemCount == stage.parts.count else {
            throw .verificationFailed(Self.partsMessage)
        }
        try withForm(of: Self.opening(run.secrets), opening: stage.source) { form throws(JobError) in
            let check = Check(expectations: [.preserved(from: stage.facts)], secrets: JobSecrets(input: form))
            for (index, part) in stage.parts.enumerated() {
                try run.checkCancelled()
                let isAtAnEnd = index == 0 || index == stage.parts.count - 1
                try verify(
                    try StagedFolder.item(named: part.name, in: output.url), pageCount: part.pages.count, check,
                    reopening: isAtAnEnd)
            }
        }
    }
}
