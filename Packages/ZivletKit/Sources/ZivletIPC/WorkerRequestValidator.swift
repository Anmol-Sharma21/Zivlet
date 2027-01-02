import Darwin
import EngineVision
import Foundation
import ZivletCore
import ZivletEngineKit

/// The worker's boundary check: every request is validated before any engine sees it.
/// Paths must be absolute `file:` paths with no `..` component and no control character; an input must be a regular
/// file at its last component (`lstat`, so a symlink is refused); a staged file must be `staged.<ext>`, or a staged
/// folder `staged`, inside an existing `.zivlet-<job>` folder; a plan must name an engine this worker hosts; a byte
/// limit must be positive; a PDF or an Office file to lock must be within its size limit, measured here whatever the
/// app said. Passwords come only with a protect or PDF tool job's steps, a conversion of a file that can be
/// locked, and text or code jobs whose inputs are all PDFs; each is 1…127 bytes, at most one per role.
public struct WorkerRequestValidator: Sendable {
    public static let misplacedSecrets = JobError.internalInvariant("Passwords came with a request that takes none.")
    /// More files than this in one inspection are refused, as Read QR refuses more files.
    public static let maximumInspections = 500
    public static let tooManyInspections = JobError.internalInvariant(
        "An inspection takes 1 to \(maximumInspections) files.")
    private static let foreignStage = "An Office plan has another engine's stage."
    private static let noCopy = "The job's copy of its input is gone."
    static let badMemberCount = JobError.internalInvariant(
        "An archive is made of \(ArchiveCreateJob.memberCounts.lowerBound) to \(ArchiveCreateJob.memberCounts.upperBound) items."
    )
    /// R6 reads at most 127 bytes of a password (ISO 32000-2 §7.6.4.3.3).
    public static let passwordBytes = 1...127

    public let hostedEngines: Set<EngineID>

    public init(hostedEngines: Set<EngineID>) {
        self.hostedEngines = hostedEngines
    }

    public func validate(_ request: WorkerRequest) throws(JobError) {
        try checkSecrets(of: request)
        switch request {
        case .ping, .capabilities, .cancel: return
        case .prepare(let job, let workspace, _):
            guard workspace.job == job.id else { throw .internalInvariant("The workspace belongs to another job.") }
            for input in job.inputs {
                try Self.checkInput(input.url)
                if input.format == .pdf { try PDFLimits.check(fileAt: input.url) }
            }
            guard job.recognitionLanguages.allSatisfy({ LanguageTag(identifier: $0) != nil }) else {
                throw .internalInvariant("A recognition language must be a language and a script.")
            }
            if case .protect = job.operation, ProtectFamily(format: job.input.format) == .office {
                try OfficeFileLimits.check(fileAt: job.input.url)
            }
            guard Self.isSafeFileURL(job.destination) else { throw .invalidDestination }
            try Self.checkStaged(workspace.stagedFile)
        case .execute(_, let plan, let limit, _):
            try Self.check(limit: limit)
            try check(plan)
        case .verify(let output, let plan, _):
            try Self.check(output, of: plan)
            if plan.engine == .office {
                try checkOfficeVerify(output, plan)
            } else {
                try check(plan)
            }
        case .recognizeText(let job, _):
            try checkVision()
            try Self.check(job)
        case .textCapabilities:
            try checkVision()
        case .warmUpText(_, let languages):
            try checkVision()
            try Self.check(languages)
        case .readCodes(let job, _):
            try checkVision()
            try Self.check(job)
        case .inspectPDFs(let files):
            try checkInspection(files, by: .pdf)
        case .inspectOffice(let files):
            try checkInspection(files, by: .office)
        case .inspectArchives(let files):
            try checkInspection(files, by: .archive)
        case .createArchive(let job, let workspace, let limit, _): try check(job, workspace, limit)
        #if DEBUG
            case .selfKillForTesting, .setIdleForTesting, .probeConfinementForTesting: return
        #endif
        }
    }

    private func checkInspection(_ files: [URL], by engine: EngineID) throws(JobError) {
        guard hostedEngines.contains(engine) else { throw .engineMissing(engine) }
        guard (1...Self.maximumInspections).contains(files.count) else { throw Self.tooManyInspections }
        for file in files { try Self.checkInput(file) }
    }

    /// Where passwords may come, and their shape.
    private func checkSecrets(of request: WorkerRequest) throws(JobError) {
        guard let secrets = request.secrets else { return }
        guard Self.mayCarrySecrets(request) else { throw Self.misplacedSecrets }
        guard secrets.haveOnePlaceEach(otherInputs: Self.otherInputs(of: request)),
            secrets.byteCounts.allSatisfy(Self.passwordBytes.contains)
        else { throw .unsupportedInput(.badPassword) }
    }

    /// How many other inputs a request's passwords may be for: a merge's own count, and the largest merge's for a PDF
    /// plan, which names no job.
    private static func otherInputs(of request: WorkerRequest) -> Int {
        switch request {
        case .prepare(let job, _, _): job.inputs.count - 1
        case .execute(_, let plan, _, _), .verify(_, let plan, _):
            plan.engine == .pdf ? PDFLimits.maxMergeInputs - 1 : 0
        default: 0
        }
    }

    /// A protect or PDF tool job's steps (its plans are the PDF, the Office or the archive engine's), a conversion of a
    /// file that can be locked (its input's password only), and text or code jobs of PDFs only. A ZIP has the password
    /// it opens with and the one it gets, and no owner's.
    private static func mayCarrySecrets(_ request: WorkerRequest) -> Bool {
        switch request {
        case .prepare(let job, _, _):
            switch job.operation {
            case .protect: return job.input.format != .zip || hasArchiveRoles(request)
            case .pdfTool: return true
            case .extract: return job.input.format == .zip && request.secrets?.roles == [.input]
            case .convert:
                return LockableInputs.conversion.contains(job.input.format) && request.secrets?.roles == [.input]
            }
        case .execute(_, let plan, _, _), .verify(_, let plan, _):
            guard plan.engine == .archive else { return plan.engine == .pdf || plan.engine == .office }
            // Only LOCK · UNLOCK gives a ZIP a password; every other job just opens it.
            let givesOne = plan.stages.contains { $0.archive?.work.setsPasswords == true }
            return !givesOne ? request.secrets?.roles == [.input] : hasArchiveRoles(request)
        case .recognizeText(let job, _): return allPDFs(job.inputs)
        case .readCodes(let job, _): return allPDFs(job.inputs)
        case .createArchive: return request.secrets?.roles == [.newUser]
        default: return false
        }
    }

    private static func hasArchiveRoles(_ request: WorkerRequest) -> Bool {
        request.secrets?.roles.allSatisfy { $0 == .input || $0 == .newUser } ?? true
    }

    private static func allPDFs(_ urls: [URL]) -> Bool {
        !urls.isEmpty && urls.allSatisfy { $0.pathExtension.lowercased() == "pdf" }
    }

    /// The one request whose inputs may be folders. What is in them is checked as it is read, by the creator.
    private func check(_ job: ArchiveCreateJob, _ workspace: JobWorkspace, _ limit: Int64?) throws(JobError) {
        guard hostedEngines.contains(.archive) else { throw .engineMissing(.archive) }
        guard workspace.job == job.id else { throw .internalInvariant("The workspace belongs to another job.") }
        guard ArchiveCreateJob.memberCounts.contains(job.members.count) else { throw Self.badMemberCount }
        try Self.check(limit: limit)
        for member in job.members {
            guard Self.isSafeFileURL(member), [S_IFREG, S_IFDIR].contains(Self.fileType(member.path)) else {
                throw .unsupportedInput(.notAFile)
            }
        }
        try Self.checkStaged(workspace.stagedFile)
    }

    private static func check(limit: Int64?) throws(JobError) {
        if let limit, limit <= 0 { throw .internalInvariant("The output byte limit must be positive.") }
    }

    private func checkVision() throws(JobError) {
        guard hostedEngines.contains(.vision) else { throw .engineMissing(.vision) }
    }

    /// 1…200 inputs, each a regular file at a safe absolute path; 1…4 languages.
    static func check(_ job: TextJob) throws(JobError) {
        guard (1...TextJob.maximumInputs).contains(job.inputs.count) else {
            throw .internalInvariant("A text job needs 1 to \(TextJob.maximumInputs) files.")
        }
        try check(job.languages)
        for input in job.inputs { try checkInput(input) }
    }

    /// 1…500 inputs, each a regular file at a safe absolute path; a page limit of 1…500.
    static func check(_ job: CodeJob) throws(JobError) {
        guard (1...CodeJob.maximumInputs).contains(job.inputs.count) else {
            throw .internalInvariant("A code job needs 1 to \(CodeJob.maximumInputs) files.")
        }
        guard (1...PDFTextSource.pageLimit).contains(job.pageLimit) else {
            throw .internalInvariant("A code job's page limit must be 1 to \(PDFTextSource.pageLimit).")
        }
        for input in job.inputs { try checkInput(input) }
    }

    static func check(_ languages: [LanguageTag]) throws(JobError) {
        guard (1...TextJob.maximumLanguages).contains(languages.count) else {
            throw .internalInvariant("Text recognition needs 1 to \(TextJob.maximumLanguages) languages.")
        }
    }

    /// The Office engine compares its result with the job's private copy, never with the user's file, which may have
    /// moved or changed by now; the other engines still read the source.
    private func checkOfficeVerify(_ output: StagedOutput, _ plan: ExecutionPlan) throws(JobError) {
        guard hostedEngines.contains(.office) else { throw .engineMissing(.office) }
        try Self.checkStaged(plan.stagedFile)
        guard plan.stages.allSatisfy({ $0.office != nil }) else { throw .internalInvariant(Self.foreignStage) }
        let copy = PrivateInput.place(for: output.url)
        guard Self.fileType(copy.path) == S_IFREG else { throw .verificationFailed(Self.noCopy) }
        try OfficeFileLimits.check(fileAt: copy)
    }

    private func check(_ plan: ExecutionPlan) throws(JobError) {
        guard hostedEngines.contains(plan.engine) else { throw .engineMissing(plan.engine) }
        try Self.checkStaged(plan.stagedFile)
        for spec in plan.stages.compactMap(\.image) { try Self.checkInput(spec.source) }
        for source in plan.stages.flatMap(\.pdfSources) {
            try Self.checkInput(source)
            try PDFLimits.check(fileAt: source)
        }
        for stage in plan.stages.compactMap(\.office) {
            try Self.checkInput(stage.source)
            try OfficeFileLimits.check(fileAt: stage.source)
        }
        for stage in plan.stages.compactMap(\.archive) {
            guard stage.volumes.count < ExtractSpec.maxVolumes else { throw .unsupportedInput(.tooLarge) }
            for file in [stage.source] + stage.volumes { try Self.checkInput(file) }
        }
    }

    /// An absolute `file:` URL whose path has no `..` component and no control character (NUL included).
    static func isSafeFileURL(_ url: URL) -> Bool {
        let path = url.path
        return url.isFileURL && path.hasPrefix("/") && !path.split(separator: "/").contains("..")
            && !path.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }

    /// Also asked in the app before a group is sent, so one such file does not cost the others their answers.
    package static func checkInput(_ url: URL) throws(JobError) {
        guard isSafeFileURL(url), fileType(url.path) == S_IFREG else { throw .unsupportedInput(.notAFile) }
    }

    /// The staged file or folder itself may not exist yet; when it does, `staged.<ext>` must be a regular file and
    /// `staged` (a job that writes several files) a directory.
    static func checkStaged(_ url: URL) throws(JobError) {
        let folder = url.deletingLastPathComponent()
        let name = url.lastPathComponent
        let isFolder = name == JobWorkspace.stagedFileStem
        guard isSafeFileURL(url), isFolder || name.hasPrefix(JobWorkspace.stagedFileStem + "."),
            folder.lastPathComponent.hasPrefix(JobWorkspace.stagingFolderPrefix), fileType(folder.path) == S_IFDIR
        else { throw .invalidDestination }
        if let type = fileType(url.path), type != (isFolder ? S_IFDIR : S_IFREG) { throw .invalidDestination }
    }

    /// The output is this plan's own, and has the shape it claims: a file, or the folder with a count; only a tree
    /// names an item, and that is one path component.
    private static func check(_ output: StagedOutput, of plan: ExecutionPlan) throws(JobError) {
        try checkStaged(output.url)
        guard output.url.deletingLastPathComponent().path == plan.stagedFile.deletingLastPathComponent().path else {
            throw .invalidDestination
        }
        let isFolder = output.url.lastPathComponent == JobWorkspace.stagedFileStem
        guard output.byteCount >= 0, isFolder ? (output.itemCount ?? 0) > 0 : output.itemCount == nil && !output.isTree,
            output.publishedItem.map({ output.isTree && isOneComponent($0) }) ?? true
        else { throw .internalInvariant("The staged output does not have the shape it claims.") }
    }

    /// By scalars: "/" and a combining mark after it are one `Character`.
    private static func isOneComponent(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".."
            && !name.unicodeScalars.contains { $0 == "/" || $0.properties.generalCategory == .control }
    }

    /// The type bits of the last path component, without following a symlink; nil when nothing is there.
    static func fileType(_ path: String) -> mode_t? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return info.st_mode & S_IFMT
    }
}
