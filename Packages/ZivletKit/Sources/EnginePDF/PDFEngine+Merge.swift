import Foundation
import ZivletCore
import ZivletEngineKit

/// Merge. The output is never encrypted, so it keeps no input's restrictions either:
/// each locked input needs its owner password, or a file that grants everything.
extension PDFEngine {
    func mergePlan(
        _ sources: [URL], workspace: JobWorkspace, secrets: JobSecrets?, flag: CancellationFlag
    ) throws(JobError) -> ExecutionPlan {
        try Self.refuseStrayPasswords(secrets, otherInputs: sources.count - 1)
        var facts: [PDFPreflight] = []
        var pages = 0
        for (index, source) in sources.enumerated() {
            if flag.isCancelled { throw .cancelled }
            let found = try mergeInput(source, index: index, secrets: secrets)
            pages += found.pageCount
            // qpdf's merge loads every file before it can count, so the sum is refused here.
            if limits.maxPages != 0, pages > limits.maxPages { throw .unsupportedInput(.tooManyPages) }
            facts.append(found)
        }
        return try PDFToolPlanner.merge(sources, facts: facts, stagedFile: workspace.stagedFile)
    }

    /// The facts of the input at `index`, whose restrictions may all be lifted.
    private func mergeInput(_ source: URL, index: Int, secrets: JobSecrets?) throws(JobError) -> PDFPreflight {
        try PDFLimits.check(fileAt: source)
        let facts: PDFPreflight
        do {
            facts = try openInput(source, Self.mergePassword(index, secrets))
        } catch {
            throw error == .wrongPassword || error == .passwordRequired ? .wrongPasswordForInput(index) : error
        }
        guard facts.encryption == .none || Self.mayRemoveEncryption(facts) else {
            throw .permissionNeeded(.allPermissions, input: index)
        }
        return facts
    }

    /// `index` counts the job's inputs; `JobSecrets.others` counts those after the first.
    private static func mergePassword(_ index: Int, _ secrets: JobSecrets?) -> JobSecret? {
        index == 0 ? opening(secrets) : secrets?.others[index - 1]
    }

    func merge(_ stage: PDFMergeStage, _ run: Run) throws(JobError) -> StagedOutput {
        let bytes = stage.sources.map(Self.size(of:)).reduce(0, +)
        try run.checkRoom(for: bytes)
        try withInputs(stage.sources[...], secrets: run.secrets) { inputs throws(JobError) in
            try run.checkCancelled()
            try Self.releaseClaim(run.staged)
            try guarded(inputBytes: bytes) { () throws(PDFEngineError) in
                try QPDFPagesBridge.merge(
                    inputs, limits: limits.writing(atMost: run.context.outputByteLimit), to: run.staged)
            }
        }
        return StagedOutput(format: .pdf, url: run.staged, byteCount: Self.size(of: run.staged))
    }

    /// Each source with the form of its password that opens it; the forms live until `body` has run with them all.
    private func withInputs(
        _ sources: ArraySlice<URL>, opened: [QPDFPagesBridge.Input] = [], secrets: JobSecrets?,
        _ body: ([QPDFPagesBridge.Input]) throws(JobError) -> Void
    ) throws(JobError) {
        guard let source = sources.first else { return try body(opened) }
        let typed = Self.mergePassword(sources.startIndex, secrets)
        try withForm(of: typed, opening: source) { form throws(JobError) in
            try withInputs(
                sources.dropFirst(), opened: opened + [.init(url: source, password: form)], secrets: secrets, body)
        }
    }

    static func check(_ stage: PDFMergeStage) -> [PDFExpectation] {
        [
            .unlocked, .outline(stage.outlineCount),
            .fieldsOnPages(stage.fieldsOnPages, signatures: stage.signaturesOnPages, inForm: stage.hasForm),
        ]
    }
}
