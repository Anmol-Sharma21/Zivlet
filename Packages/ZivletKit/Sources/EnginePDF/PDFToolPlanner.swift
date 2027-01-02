import Foundation
import ZivletCore
import ZivletEngineKit

/// The pure half of the PDF tools: what pre-flight read of the inputs in, a one-stage plan out.
/// A plan holds no password and nothing about how to encrypt.
enum PDFToolPlanner {
    static func merge(_ sources: [URL], facts: [PDFPreflight], stagedFile: URL) throws(JobError) -> ExecutionPlan {
        let anyEncrypted = facts.contains { $0.encryption != .none }
        let stage = PDFMergeStage(
            sources: sources, pageCount: facts.map(\.pageCount).reduce(0, +),
            fieldsOnPages: facts.map(\.fieldsOnPages).reduce(0, +),
            signaturesOnPages: facts.map(\.signaturesOnPages).reduce(0, +),
            hasForm: facts.contains { $0.hasAcroForm && $0.fieldsOnPages > 0 },
            outlineCount: facts.first?.outlineCount ?? 0, anyEncrypted: anyEncrypted)
        let tagsAreLost = facts.dropFirst().contains(where: \.isTagged)
        return try plan(
            .pdfMerge(stage), stagedFile: stagedFile,
            notes: (anyEncrypted ? [.passwordRemoved] : []) + (tagsAreLost ? [.tagsNotKept] : [])
                + signatureNotes(facts.map(\.signatureFieldCount).reduce(0, +)))
    }

    /// The window checked the ranges while they were typed; they are checked again against the file as it is now.
    static func split(
        _ input: InputItem, _ mode: SplitMode, facts: PDFPreflight, stagedFile: URL
    ) throws(JobError) -> ExecutionPlan {
        let parts: [SplitPart]
        do {
            parts = try SplitParts.make(mode, pageCount: facts.pageCount)
        } catch {
            throw .unsupportedInput(rejection(error))
        }
        let namer = OutputNamer()
        let base = namer.baseName(of: input.fileName)
        let named = parts.map { part in
            PDFSplitStage.Part(name: name(part.label, base: base, count: parts.count, namer), pages: part.pages)
        }
        return try plan(
            .pdfSplit(PDFSplitStage(source: input.url, parts: named, facts: facts)), stagedFile: stagedFile,
            notes: signatureNotes(facts.signatureFieldCount))
    }

    /// Said for any file with a signature field: whether one is signed is not known, and a signature that is there
    /// does not outlive a rewrite, whichever job does it.
    static func signatureNotes(_ signatureFields: Int) -> [PlanNote] { signatureFields > 0 ? [.signaturesBroken] : [] }

    /// PDFKit redraws the file for every level but Lossless, and what is not drawn may not survive.
    static func compress(_ stage: PDFCompressStage, stagedFile: URL) throws(JobError) -> ExecutionPlan {
        let facts = stage.facts
        let isAtRisk =
            facts.fieldCount > 0 || facts.signatureFieldCount > 0 || facts.isTagged || facts.hasEmbeddedFiles
            || facts.hasJavaScript
        return try plan(
            .pdfCompress(stage), stagedFile: stagedFile,
            notes: (isAtRisk && stage.level != .lossless ? [.lossyOnForms] : [])
                + signatureNotes(facts.signatureFieldCount))
    }

    private static func rejection(_ error: PageRangeError) -> InputRejection {
        switch error {
        case .singlePage: .singlePage
        case .tooManyPages: .tooManyPages
        default: .badPageRange
        }
    }

    private static func name(_ label: SplitPart.Label, base: String, count: Int, _ namer: OutputNamer) -> String {
        switch label {
        case .numbered(let index): namer.splitPart(base: base, index: index, count: count)
        case .odd: namer.splitHalf(base: base, .odd)
        case .even: namer.splitHalf(base: base, .even)
        }
    }

    private static func plan(
        _ stage: Stage, stagedFile: URL, notes: [PlanNote] = []
    ) throws(JobError) -> ExecutionPlan {
        do {
            return try ExecutionPlan(
                engine: .pdf, stages: [stage], stageWeights: [1], lanes: [.cpu], outputFormat: .pdf,
                stagedFile: stagedFile, notes: notes)
        } catch {
            throw .internalInvariant(PDFEngine.planMessage)
        }
    }
}
