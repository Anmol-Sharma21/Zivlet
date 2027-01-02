import EngineVision
import Foundation
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit
import ZivletIPC

/// Real files in a temporary folder: an input, a directory, a symlink to a system file and a claimed staging folder.
struct ValidatorRig {
    let dir: TempDir
    let job = JobID()
    let input: URL
    let staged: URL
    let validator = WorkerRequestValidator(hostedEngines: [.image, .vision])

    init() throws {
        dir = try TempDir(prefix: "zivlet-validator")
        input = try dir.file("photo.png")
        let folder = try dir.folder(".zivlet-\(job)")
        staged = folder.appending(path: "staged.jpg")
        try Data().write(to: staged)
        try dir.folder("folder.png")
        try FileManager.default.createSymbolicLink(
            at: dir.url.appending(path: "hosts.png"), withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
    }

    func prepare(input name: String = "photo.png", staged: URL? = nil) throws -> WorkerRequest {
        let item = try InputItem(url: dir.url.appending(path: name), format: .png, byteCount: 4)
        let request = try JobRequest(id: job, input: item, operation: .convert(.jpg), destination: dir.url)
        return .prepare(request, JobWorkspace(job: job, stagedFile: staged ?? self.staged))
    }

    func plan(engine: EngineID = .image, staged: URL? = nil, source: URL? = nil) throws -> ExecutionPlan {
        let spec = try ImagePipelineSpec(
            source: source ?? input, destinationType: "public.jpeg", output: .raster, frames: [0], flattenAlpha: true,
            quality: 0.9, tiffLZW: false, expectedSize: PixelSize(width: 2, height: 2))
        return try ExecutionPlan(
            engine: engine, stages: [.image(spec)], stageWeights: [1], lanes: [.cpu], outputFormat: .jpg,
            stagedFile: staged ?? self.staged)
    }

    func refusal(_ request: WorkerRequest) -> JobError? {
        do {
            try validator.validate(request)
            return nil
        } catch {
            return error
        }
    }
}

@Suite("Every worker request is checked at the boundary")
struct ValidatorTests {
    @Test func wellFormedRequestsPass() throws {
        let rig = try ValidatorRig()
        let output = StagedOutput(format: .jpg, url: rig.staged, byteCount: 0)
        for request in [
            try rig.prepare(), .execute(rig.job, try rig.plan(), outputByteLimit: 1_000),
            .execute(rig.job, try rig.plan(), outputByteLimit: nil), .verify(output, try rig.plan()), .ping,
            .capabilities, .cancel(rig.job),
        ] {
            #expect(rig.refusal(request) == nil, "\(request)")
        }
    }

    @Test func aSymlinkOrAFolderIsNotAnInput() throws {
        let rig = try ValidatorRig()
        #expect(rig.refusal(try rig.prepare(input: "hosts.png")) == .unsupportedInput(.notAFile))
        #expect(rig.refusal(try rig.prepare(input: "folder.png")) == .unsupportedInput(.notAFile))
        #expect(rig.refusal(try rig.prepare(input: "missing.png")) == .unsupportedInput(.notAFile))
        let viaSymlink = try rig.plan(source: rig.dir.url.appending(path: "hosts.png"))
        #expect(rig.refusal(.execute(rig.job, viaSymlink, outputByteLimit: nil)) == .unsupportedInput(.notAFile))
    }

    @Test func aStagedFileMustSitInAStagingFolderUnderItsOwnName() throws {
        let rig = try ValidatorRig()
        let loose = rig.dir.url.appending(path: "staged.jpg")
        let renamed = rig.staged.deletingLastPathComponent().appending(path: "output.jpg")
        let unclaimed = rig.dir.url.appending(path: ".zivlet-other/staged.jpg")
        for staged in [loose, renamed, unclaimed] {
            #expect(rig.refusal(try rig.prepare(staged: staged)) == .invalidDestination, "\(staged.path)")
            let output = StagedOutput(format: .jpg, url: staged, byteCount: 0)
            #expect(rig.refusal(.verify(output, try rig.plan())) == .invalidDestination, "\(staged.path)")
        }
    }

    /// A job that writes several files names the folder `staged`, which may not exist yet.
    @Test func aStagedFolderPassesAbsentOrAsAFolderButNotAsAFileOrASymlink() throws {
        let rig = try ValidatorRig()
        let folder = rig.staged.deletingLastPathComponent().appending(path: "staged")
        let verify = WorkerRequest.verify(
            StagedOutput(format: .jpg, url: folder, byteCount: 0, itemCount: 2), try rig.plan(staged: folder))
        #expect(rig.refusal(verify) == nil)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        #expect(rig.refusal(verify) == nil)

        try FileManager.default.removeItem(at: folder)
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: rig.dir.url)
        #expect(rig.refusal(verify) == .invalidDestination)
        try FileManager.default.removeItem(at: folder)
        try Data().write(to: folder)
        #expect(rig.refusal(verify) == .invalidDestination)
    }

    /// The shape a staged output claims must fit its place, before an engine opens anything by it.
    @Test func aTreeIsAFolderOfThisPlanWithACountAndOneSafeItem() throws {
        let rig = try ValidatorRig()
        let staging = rig.staged.deletingLastPathComponent()
        let folder = staging.appending(path: "staged")
        let plan = try rig.plan()
        func refusal(
            _ url: URL, count: Int? = 2, isTree: Bool = true, item: String? = nil, bytes: Int64 = 0
        ) -> JobError? {
            rig.refusal(
                .verify(
                    StagedOutput(
                        format: .zip, url: url, byteCount: bytes, itemCount: count, isTree: isTree,
                        publishedItem: item), plan))
        }
        for item in [nil, "Photos", "log.txt", "R\u{E9}sum\u{E9}", "a b"] {
            #expect(refusal(folder, item: item) == nil)
        }
        #expect(refusal(folder, isTree: false) == nil, "a flat folder")
        for item in ["", ".", "..", "../x", "a/b", "/etc", "a/\u{301}b", "a\0b", "a\nb"] {
            #expect(refusal(folder, item: item) == Self.badShape, "\(item.debugDescription)")
        }
        #expect(refusal(folder, isTree: false, item: "Photos") == Self.badShape, "only a tree has such an item")
        #expect(refusal(folder, count: nil) == Self.badShape && refusal(folder, count: 0) == Self.badShape)
        #expect(refusal(folder, count: nil, isTree: false) == Self.badShape)
        #expect(refusal(rig.staged) == Self.badShape && refusal(rig.staged, isTree: false) == Self.badShape)
        #expect(refusal(rig.staged, count: nil) == Self.badShape)
        #expect(refusal(folder, bytes: -1) == Self.badShape)
    }

    @Test func anOutputOfAnotherJobIsNotVerifiedWithThisPlan() throws {
        let rig = try ValidatorRig()
        let other = try rig.dir.folder(".zivlet-\(JobID())/staged")
        let output = StagedOutput(format: .zip, url: other, byteCount: 0, itemCount: 1, isTree: true)
        #expect(rig.refusal(.verify(output, try rig.plan())) == .invalidDestination)
    }

    private static let badShape = JobError.internalInvariant("The staged output does not have the shape it claims.")

    @Test func aStagedFileIsNotAFolderNorTheFolderLoose() throws {
        let rig = try ValidatorRig()
        try FileManager.default.removeItem(at: rig.staged)
        try FileManager.default.createDirectory(at: rig.staged, withIntermediateDirectories: false)
        #expect(rig.refusal(try rig.prepare()) == .invalidDestination)
        let loose = try rig.dir.folder("staged")
        #expect(rig.refusal(try rig.prepare(staged: loose)) == .invalidDestination)
    }

    @Test func relativeDottedOrControlPathsAreRefused() throws {
        let rig = try ValidatorRig()
        let dotted = URL(fileURLWithPath: rig.staged.deletingLastPathComponent().path + "/../x/staged.jpg")
        let relative = try #require(URL(string: "staged.jpg"))
        let control = URL(fileURLWithPath: rig.staged.deletingLastPathComponent().path + "/staged\u{1}.jpg")
        let web = try #require(URL(string: "https://example.invalid/staged.jpg"))
        for staged in [dotted, relative, control, web] {
            #expect(rig.refusal(.execute(rig.job, try rig.plan(staged: staged), outputByteLimit: nil)) != nil)
        }
        let dottedSource = URL(fileURLWithPath: rig.dir.url.path + "/x/../photo.png")
        #expect(
            rig.refusal(.execute(rig.job, try rig.plan(source: dottedSource), outputByteLimit: nil))
                == .unsupportedInput(.notAFile))
    }

    @Test func anEngineTheWorkerDoesNotHostIsMissing() throws {
        let rig = try ValidatorRig()
        #expect(
            rig.refusal(.execute(rig.job, try rig.plan(engine: .media), outputByteLimit: nil)) == .engineMissing(.media)
        )
        let output = StagedOutput(format: .jpg, url: rig.staged, byteCount: 0)
        #expect(rig.refusal(.verify(output, try rig.plan(engine: .media))) == .engineMissing(.media))
    }

    @Test func aWorkerWithoutThePDFEngineRefusesPDFPlans() throws {
        let rig = try ValidatorRig()
        #expect(
            rig.refusal(.execute(rig.job, try rig.plan(engine: .pdf), outputByteLimit: nil)) == .engineMissing(.pdf))
    }

    @Test func aPDFPlanNeedsARegularFileAsItsSource() throws {
        let rig = try ValidatorRig()
        let validator = WorkerRequestValidator(hostedEngines: [.pdf])
        let plan = { (source: URL) in
            try ExecutionPlan(
                engine: .pdf, stages: [.pdf(PDFStage(source: source, encryption: .keep, pageCount: 1))],
                stageWeights: [1], lanes: [.cpu], outputFormat: .pdf, stagedFile: rig.staged)
        }
        #expect(throws: Never.self) {
            try validator.validate(.execute(rig.job, try plan(rig.input), outputByteLimit: nil))
        }
        for source in ["hosts.png", "folder.png", "missing.pdf"].map({ rig.dir.url.appending(path: $0) }) {
            #expect(throws: JobError.unsupportedInput(.notAFile)) {
                try validator.validate(.execute(rig.job, try plan(source), outputByteLimit: nil))
            }
        }
    }

    @Test func everySourceOfAMergeMustBeARegularFile() throws {
        let rig = try ValidatorRig()
        let validator = WorkerRequestValidator(hostedEngines: [.pdf])
        let request = { (last: URL) in
            let stage = PDFMergeStage(
                sources: [rig.input, last], pageCount: 2, anyEncrypted: false)
            let plan = try ExecutionPlan(
                engine: .pdf, stages: [.pdfMerge(stage)], stageWeights: [1], lanes: [.cpu], outputFormat: .pdf,
                stagedFile: rig.staged)
            return WorkerRequest.execute(rig.job, plan, outputByteLimit: nil)
        }
        #expect(throws: Never.self) { try validator.validate(try request(rig.input)) }
        for name in ["hosts.png", "folder.png", "missing.pdf"] {
            #expect(throws: JobError.unsupportedInput(.notAFile)) {
                try validator.validate(try request(rig.dir.url.appending(path: name)))
            }
        }
    }

    @Test func anArchivePlanNeedsARegularFileAsItsSource() throws {
        let rig = try ValidatorRig()
        let validator = WorkerRequestValidator(hostedEngines: [.archive])
        let plan = { (source: URL) in
            try ExecutionPlan(
                engine: .archive,
                stages: [.archive(ArchiveStage(source: source, sourceFormat: .zip, work: .convert))],
                stageWeights: [1], lanes: [.cpu], outputFormat: .tar, stagedFile: rig.staged)
        }
        try validator.validate(.execute(rig.job, try plan(rig.input), outputByteLimit: nil))
        for source in ["hosts.png", "folder.png", "missing.zip"].map({ rig.dir.url.appending(path: $0) }) {
            #expect(throws: JobError.unsupportedInput(.notAFile)) {
                try validator.validate(.execute(rig.job, try plan(source), outputByteLimit: nil))
            }
        }
        #expect(
            rig.refusal(.execute(rig.job, try plan(rig.input), outputByteLimit: nil)) == .engineMissing(.archive))
    }

    @Test func aTextJobNeedsSafeRegularFilesAndLanguages() throws {
        let rig = try ValidatorRig()
        let job = { (inputs: [URL], languages: [LanguageTag]) in
            WorkerRequest.recognizeText(TextJob(id: rig.job, inputs: inputs, languages: languages))
        }
        #expect(rig.refusal(job([rig.input], [.hindi, .english])) == nil)
        #expect(rig.refusal(.textCapabilities) == nil)
        #expect(rig.refusal(.warmUpText(rig.job, [.english])) == nil)
        for name in ["hosts.png", "folder.png"] {
            #expect(rig.refusal(job([rig.dir.url.appending(path: name)], [.english])) == .unsupportedInput(.notAFile))
        }
        guard case .internalInvariant = rig.refusal(job([], [.english])) else {
            Issue.record("an empty job passed")
            return
        }
        guard case .internalInvariant = rig.refusal(job([rig.input], [])) else {
            Issue.record("a job without languages passed")
            return
        }
        let many = Array(repeating: rig.input, count: TextJob.maximumInputs + 1)
        guard case .internalInvariant = rig.refusal(job(many, [.english])) else {
            Issue.record("too many inputs passed")
            return
        }
        guard case .internalInvariant = rig.refusal(.warmUpText(rig.job, [])) else {
            Issue.record("a warm-up without languages passed")
            return
        }
    }

    @Test func aCodeJobNeedsOneTo500SafeRegularFilesAndAPageLimit() throws {
        let rig = try ValidatorRig()
        let job = { (inputs: [URL], pages: Int) in
            WorkerRequest.readCodes(CodeJob(id: rig.job, inputs: inputs, pageLimit: pages))
        }
        #expect(rig.refusal(job([rig.input], 500)) == nil)
        #expect(rig.refusal(job(Array(repeating: rig.input, count: CodeJob.maximumInputs), 1)) == nil)
        for name in ["hosts.png", "folder.png"] {
            #expect(rig.refusal(job([rig.dir.url.appending(path: name)], 500)) == .unsupportedInput(.notAFile))
        }
        let relative = try #require(URL(string: "relative.png"))
        #expect(rig.refusal(job([relative], 500)) == .unsupportedInput(.notAFile))
        let refused = [
            job([], 500), job(Array(repeating: rig.input, count: CodeJob.maximumInputs + 1), 500),
            job([rig.input], 0), job([rig.input], 501),
        ]
        for request in refused {
            guard case .internalInvariant = rig.refusal(request) else {
                Issue.record("passed: \(request)")
                continue
            }
        }
        let imageOnly = WorkerRequestValidator(hostedEngines: [.image])
        #expect(throws: JobError.engineMissing(.vision)) { try imageOnly.validate(job([rig.input], 500)) }
    }

    @Test func aWorkerWithoutVisionRefusesTextJobs() throws {
        let rig = try ValidatorRig()
        let imageOnly = WorkerRequestValidator(hostedEngines: [.image])
        let request = WorkerRequest.recognizeText(TextJob(id: rig.job, inputs: [rig.input], languages: [.english]))
        #expect(throws: JobError.engineMissing(.vision)) { try imageOnly.validate(request) }
        #expect(throws: JobError.engineMissing(.vision)) { try imageOnly.validate(.textCapabilities) }
    }

    @Test func aByteLimitMustBePositive() throws {
        let rig = try ValidatorRig()
        for limit: Int64 in [0, -1] {
            guard case .internalInvariant = rig.refusal(.execute(rig.job, try rig.plan(), outputByteLimit: limit))
            else {
                Issue.record("limit \(limit) passed")
                continue
            }
        }
    }

    @Test func aWorkspaceForAnotherJobIsRefused() throws {
        let rig = try ValidatorRig()
        guard case .prepare(let request, let workspace, _) = try rig.prepare() else { return }
        let other = WorkerRequest.prepare(request, JobWorkspace(job: JobID(), stagedFile: workspace.stagedFile))
        guard case .internalInvariant = rig.refusal(other) else {
            Issue.record("a workspace of another job passed")
            return
        }
    }
}

/// A PDF over the input limit is refused in the worker too, whatever the app said.
@Suite("The worker refuses a PDF over the size limit")
struct ValidatorPDFSizeTests {
    private func sparse(_ rig: ValidatorRig, bytes: Int64) throws -> URL {
        let url = try rig.dir.file("big.pdf", "%PDF-1.7\n")
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(bytes))
        try handle.close()
        return url
    }

    private func pdfPlan(_ rig: ValidatorRig, source: URL) throws -> ExecutionPlan {
        try ExecutionPlan(
            engine: .pdf, stages: [.pdf(PDFStage(source: source, encryption: .keep, pageCount: 1))],
            stageWeights: [1], lanes: [.cpu], outputFormat: .pdf, stagedFile: rig.staged)
    }

    private func prepare(_ rig: ValidatorRig, source: URL) throws -> WorkerRequest {
        let item = try InputItem(url: source, format: .pdf, byteCount: 4)
        let request = try JobRequest(id: rig.job, input: item, operation: .convert(.png), destination: rig.dir.url)
        return .prepare(request, JobWorkspace(job: rig.job, stagedFile: rig.staged))
    }

    @Test func aPDFStageOverTheLimitIsRefusedAndOneAtItPasses() throws {
        let rig = try ValidatorRig()
        let validator = WorkerRequestValidator(hostedEngines: [.pdf])
        let over = try sparse(rig, bytes: PDFLimits.maxInputBytes + 1)

        #expect(throws: JobError.unsupportedInput(.pdfTooLarge)) {
            try validator.validate(.execute(rig.job, try pdfPlan(rig, source: over), outputByteLimit: nil))
        }

        let at = try sparse(rig, bytes: PDFLimits.maxInputBytes)
        try validator.validate(.execute(rig.job, try pdfPlan(rig, source: at), outputByteLimit: nil))
    }

    @Test func preparingAPDFOverTheLimitIsRefused() throws {
        let rig = try ValidatorRig()
        let over = try sparse(rig, bytes: PDFLimits.maxInputBytes + 1)

        #expect(throws: JobError.unsupportedInput(.pdfTooLarge)) {
            try rig.validator.validate(try prepare(rig, source: over))
        }
    }

    @Test func anImageOfAnySizeIsNotAPDF() throws {
        let rig = try ValidatorRig()
        let handle = try FileHandle(forWritingTo: rig.input)
        try handle.truncate(atOffset: UInt64(PDFLimits.maxInputBytes) + 1)
        try handle.close()

        try rig.validator.validate(try rig.prepare())
    }

    /// Recognition languages are data from outside the worker too.
    @Test(arguments: [(["hi-Deva", "en-Latn"], true), ([], true), (["../x"], false), (["en-Latn", ""], false)])
    func recognitionLanguagesMustBeTags(languages: [String], isValid: Bool) throws {
        let rig = try ValidatorRig()
        let item = try InputItem(url: rig.dir.file("a.pdf"), format: .pdf, byteCount: 4)
        let request = try JobRequest(
            id: rig.job, input: item, operation: .convert(.txt), destination: rig.dir.url,
            recognitionLanguages: languages)
        let refused = rig.refusal(.prepare(request, JobWorkspace(job: rig.job, stagedFile: rig.staged)))
        #expect((refused == nil) == isValid)
    }
}
