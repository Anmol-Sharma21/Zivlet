import Foundation
import PDFKit
import ZivletCore
import ZivletEngineKit

/// Compress: qpdf alone for Lossless; for the other levels PDFKit redraws the
/// pictures and qpdf rewrites the result. The smallest file is kept, and none that is not smaller than the input. The
/// input's encryption stays as it is and no permission is needed.
extension PDFEngine {
    func compressPlan(
        _ source: URL, _ level: CompressLevel, workspace: JobWorkspace, secrets: JobSecrets?
    ) throws(JobError) -> ExecutionPlan {
        try Self.refuseStrayPasswords(secrets, otherInputs: 0)
        try PDFLimits.check(fileAt: source)
        let (typed, bytes) = (Self.opening(secrets), Self.size(of: source))
        let facts = try openInput(source, typed)
        // Redrawing a file that fits already would only cost quality.
        if case .fitUnder(let target) = level, bytes <= target { throw .alreadyOptimal }
        let stage = PDFCompressStage(source: source, level: level, inputBytes: bytes, facts: facts)
        return try PDFToolPlanner.compress(stage, stagedFile: workspace.stagedFile)
    }

    func compress(_ stage: PDFCompressStage, _ run: Run) throws(JobError) -> StagedOutput {
        // At most two files of about the input's size lie in the staging folder at once, beside a fit's smaller one.
        try run.checkRoom(for: Self.size(of: stage.source) * 2)
        let files = CompressFiles(staged: run.staged)
        files.remove()  // What a crash left here on a job's first attempt.
        defer { files.remove() }
        try withForm(of: Self.opening(run.secrets), opening: stage.source) { form throws(JobError) in
            let input = QPDFPagesBridge.Input(url: stage.source, password: form)
            let candidates = try candidates(stage, input, files, run)
            guard let kept = CompressCandidates.pick(candidates, under: stage.inputBytes) else {
                throw .alreadyOptimal
            }
            try run.checkCancelled()
            try Self.releaseClaim(run.staged)
            try CompressFiles.move(kept.url, to: run.staged)
        }
        return StagedOutput(format: .pdf, url: run.staged, byteCount: Self.size(of: run.staged))
    }

    private func candidates(
        _ stage: PDFCompressStage, _ input: QPDFPagesBridge.Input, _ files: CompressFiles, _ run: Run
    ) throws(JobError) -> [CompressCandidates.Candidate] {
        switch stage.level {
        case .lossless: try lossless(input, files, run)
        case .light: try redrawn(stage, input, .light, files, run)
        case .balanced: try redrawn(stage, input, .balanced, files, run)
        case .strong: try redrawn(stage, input, .strong, files, run)
        case .fitUnder(let target): [try fitted(stage, input, target, files, run)]
        }
    }

    private func lossless(
        _ input: QPDFPagesBridge.Input, _ files: CompressFiles, _ run: Run
    ) throws(JobError) -> [CompressCandidates.Candidate] {
        for (name, mode) in [
            (CompressFiles.Name.streamsKept, QPDFPagesBridge.Optimise.keepStreams), (.recompressed, .recompress),
        ] {
            try run.checkCancelled()
            try guarded(inputBytes: Self.size(of: input.url)) { () throws(PDFEngineError) in
                try QPDFPagesBridge.optimise(input, limits: limits, mode: mode, to: files.url(name))
            }
        }
        return [files.candidate(.streamsKept), files.candidate(.recompressed)]
    }

    /// The best pass that is not over `target`.
    private func fitted(
        _ stage: PDFCompressStage, _ input: QPDFPagesBridge.Input, _ target: Int64, _ files: CompressFiles, _ run: Run
    ) throws(JobError) -> CompressCandidates.Candidate {
        var passes = 0
        let found = try FitSearch.run(target: target) { rung throws(JobError) in
            files.remove(CompressFiles.Name.allCases.filter { $0 != .best })
            let candidates = try redrawn(stage, input, rung, files, run)
            guard let pass = CompressCandidates.pick(candidates, under: .max) else {
                throw .writeFailed(Self.writeMessage)
            }
            if pass.byteCount <= target, pass.byteCount > files.candidate(.best).byteCount {
                try CompressFiles.move(pass.url, to: files.url(.best))
            }
            passes += 1
            run.context.progress.report(Double(passes) / Double(FitSearch.mostPasses))
            return pass.byteCount
        }
        switch found {
        case .fits: return files.candidate(.best)
        case .unreachable(let smallest): throw .fitUnreachable(target: target, smallest: smallest)
        }
    }

    /// The input with its pictures at `setting`, as qpdf writes it, and the same packed tighter.
    private func redrawn(
        _ stage: PDFCompressStage, _ input: QPDFPagesBridge.Input, _ setting: QuartzCompressor.Setting,
        _ files: CompressFiles, _ run: Run
    ) throws(JobError) -> [CompressCandidates.Candidate] {
        try run.checkCancelled()
        let isLocked = stage.facts.encryption != .none
        if isLocked {
            try redrawLocked(input, setting, files, run)
        } else {
            try redraw(input.url, password: nil, setting, files)
            try checkingOurs(files.url(.redrawn)) { () throws(PDFEngineError) in
                _ = try PDFRewrite.normalise(staged: files.url(.redrawn))
            }
        }
        try run.checkCancelled()
        let rewritten = isLocked ? CompressFiles.Name.locked : .redrawn
        let again = QPDFPagesBridge.Input(url: files.url(rewritten), password: isLocked ? input.password : nil)
        try checkingOurs(again.url) { () throws(PDFEngineError) in
            try QPDFPagesBridge.optimise(again, limits: limits, mode: .keepStreams, to: files.url(.streamsKept))
        }
        return [files.candidate(rewritten), files.candidate(.streamsKept)]
    }

    /// PDFKit cannot use every password, and writes a file unlocked with some without any encryption. So it
    /// gets the input under a one-off password it can use and keeps, and nothing unlocked ever reaches the disk.
    private func redrawLocked(
        _ input: QPDFPagesBridge.Input, _ setting: QuartzCompressor.Setting, _ files: CompressFiles, _ run: Run
    ) throws(JobError) {
        let oneOff = JobSecret(utf8: UUID().uuidString)
        defer { oneOff.wipe() }
        let (relocked, bytes) = (files.url(.relocked), Self.size(of: input.url))
        try guarded(inputBytes: bytes) { () throws(PDFEngineError) in
            let parameters = R6Parameters(user: oneOff, owner: oneOff, permissions: .all)
            try QPDFWriterBridge.write(
                input.url, password: input.password, limits: limits, mode: .encryptR6(parameters), to: relocked)
        }
        try run.checkCancelled()
        try redraw(relocked, password: oneOff, setting, files)
        try refuseUnlocked(files.url(.redrawn))
        // Verify cannot look at the pages when PDFKit cannot use the input's own password, so they are compared here.
        let canOpen = try guarded(inputBytes: bytes) { PDFKitReopen.opened(input.url, password: input.password) != nil }
        if !canOpen, let before = try contents(of: relocked, oneOff, run) {
            try hold(files.url(.redrawn), oneOff, to: before, run)
        }
        files.remove([.relocked])
        try checkingOurs(files.url(.redrawn)) { () throws(PDFEngineError) in
            try QPDFPagesBridge.write(
                .init(url: files.url(.redrawn), password: oneOff), like: input, limits: limits, to: files.url(.locked))
        }
        files.remove([.redrawn])
    }

    /// PDFKit keeps the one-off password today. A macOS that stops doing so must not put a locked file's pages on the
    /// disk for anyone to read, so its output is looked at without a password and removed at once when it opens.
    private func refuseUnlocked(_ redrawn: URL) throws(JobError) {
        var isLocked = false
        defer { if !isLocked { unlink(redrawn.path) } }
        try checkingOurs(redrawn) { () throws(PDFEngineError) in
            let facts = try PDFInspector.inspect(redrawn, password: nil, limits: limits)
            isLocked = facts.encryption != .none && !facts.opensWithoutPassword
        }
        guard isLocked else { throw .verificationFailed(PDFVerifyFailure.encryption.message) }
    }

    private func redraw(
        _ source: URL, password: JobSecret?, _ setting: QuartzCompressor.Setting, _ files: CompressFiles
    ) throws(JobError) {
        try guarded(inputBytes: Self.size(of: source)) { () throws(PDFEngineError) in
            try redrawer(source, password, setting, files.url(.redrawn))
        }
    }

    /// A step that reads a file made here: one qpdf cannot read is a failed check, not a damaged input.
    private func checkingOurs(_ file: URL, _ step: () throws(PDFEngineError) -> Void) throws(JobError) {
        do throws(PDFEngineError) {
            try watchdog.guarding(inputBytes: Self.size(of: file), step)
        } catch {
            throw PDFRewritingEngine.rewriteError(error)
        }
    }

    func verify(_ output: StagedOutput, _ stage: PDFCompressStage, _ run: Run) throws(JobError) {
        let facts = stage.facts
        let forms = PDFExpectation.formsKept(
            fieldCount: facts.fieldCount, signatureFieldCount: facts.signatureFieldCount)
        let kept: [PDFExpectation] = [.preserved(from: facts), .outline(facts.outlineCount)]
        try withForm(of: Self.opening(run.secrets), opening: stage.source) { form throws(JobError) in
            let check = Check(
                expectations: kept + (stage.level == .lossless ? [forms] : []), secrets: JobSecrets(input: form))
            try verify(output.url, pageCount: facts.pageCount, check)
            guard stage.level != .lossless else { return }
            // A password PDFKit cannot use opens neither file here; `redrawLocked` has compared them by then.
            guard let before = try contents(of: stage.source, form, run) else { return }
            try hold(output.url, form, to: before, run)
        }
    }

    /// Every page of `file` has what the input's page had.
    private func hold(
        _ file: URL, _ password: JobSecret?, to before: [PDFPageContents], _ run: Run
    ) throws(JobError) {
        guard let after = try contents(of: file, password, run), after.count == before.count else {
            throw .verificationFailed(PDFVerifyFailure.reader.message)
        }
        if let failure = zip(after, before).lazy.compactMap({ $0.lost(from: $1) }).first {
            throw .verificationFailed(failure.message)
        }
    }

    /// What is on each page, one step of the watchdog for each, so that a long file is not taken for a stuck one. Nil
    /// when PDFKit cannot open the file with `password`.
    private func contents(
        of file: URL, _ password: JobSecret?, _ run: Run
    ) throws(JobError) -> [PDFPageContents]? {
        var opened: PDFDocument?
        guardedStep(file) { opened = PDFKitReopen.opened(file, password: password) }
        guard let document = opened else { return nil }
        let withText = Set(PDFPageContents.textPages(of: document.pageCount))
        var pages: [PDFPageContents] = []
        for index in 0..<document.pageCount {
            try run.checkCancelled()
            let page = guardedStep(file) {
                autoreleasepool { PDFPageContents(document, page: index, countingText: withText.contains(index)) }
            }
            guard let page else { return nil }
            pages.append(page)
        }
        return pages
    }
}
