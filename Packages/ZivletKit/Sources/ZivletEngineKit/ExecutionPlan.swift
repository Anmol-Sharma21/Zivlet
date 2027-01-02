import Foundation
import ZivletCore

/// One ffmpeg invocation: the complete argv (the runner prepends nothing) and the duration progress is measured
/// against (`nil` = indeterminate).
public struct FFmpegStage: Sendable, Codable, Equatable {
    public let argv: [String]
    public let expectedDurationMicros: Int64?

    public init(argv: [String], expectedDurationMicros: Int64?) {
        self.argv = argv
        self.expectedDurationMicros = expectedDurationMicros
    }
}

/// One step of a plan. Executors: ffmpeg, the ImageIO pipeline, and qpdf and libarchive
/// in the worker.
public enum Stage: Sendable, Codable, Equatable {
    case ffmpeg(FFmpegStage)
    case image(ImagePipelineSpec)
    case pdf(PDFStage)
    case office(OfficeStage)
    case pdfMerge(PDFMergeStage)
    case pdfSplit(PDFSplitStage)
    case pdfCompress(PDFCompressStage)
    case pdfRender(PDFRenderStage)
    case pdfText(PDFTextStage)
    case archive(ArchiveStage)

    /// The ffmpeg payload, or nil for another executor.
    public var ffmpeg: FFmpegStage? {
        guard case .ffmpeg(let stage) = self else { return nil }
        return stage
    }

    /// The ImageIO payload, or nil for another executor.
    public var image: ImagePipelineSpec? {
        guard case .image(let spec) = self else { return nil }
        return spec
    }

    /// The qpdf payload, or nil for another executor.
    public var pdf: PDFStage? {
        guard case .pdf(let stage) = self else { return nil }
        return stage
    }

    /// The Office payload, or nil for another executor.
    public var office: OfficeStage? {
        guard case .office(let stage) = self else { return nil }
        return stage
    }

    /// A merge's payload, or nil for another step.
    public var pdfMerge: PDFMergeStage? {
        guard case .pdfMerge(let stage) = self else { return nil }
        return stage
    }

    /// A split's payload, or nil for another step.
    public var pdfSplit: PDFSplitStage? {
        guard case .pdfSplit(let stage) = self else { return nil }
        return stage
    }

    /// A compression's payload, or nil for another step.
    public var pdfCompress: PDFCompressStage? {
        guard case .pdfCompress(let stage) = self else { return nil }
        return stage
    }

    /// The PDFs a step of the PDF engine reads, for the worker's boundary check; none for another engine's step.
    public var pdfSources: [URL] {
        switch self {
        case .ffmpeg, .image, .office, .archive: []
        case .pdf(let stage): [stage.source]
        case .pdfMerge(let stage): stage.sources
        case .pdfSplit(let stage): [stage.source]
        case .pdfCompress(let stage): [stage.source]
        case .pdfRender(let stage): [stage.source]
        case .pdfText(let stage): [stage.source]
        }
    }

    /// The libarchive payload, or nil for another executor.
    public var archive: ArchiveStage? {
        guard case .archive(let stage) = self else { return nil }
        return stage
    }
}

/// Something the result card tells the user about the output ("Animation flattened to first frame").
/// `svgRasterizedInPDF`: an SVG became a PDF page holding a picture of it, not vector art. `longGIF`: a
/// video longer than a minute became a GIF, which is large; never a refusal. `hdrToneMapped`: an HDR
/// gain-map picture was saved in standard range. `passwordNotForPreview`: see the case.
public enum PlanNote: Sendable, Codable, Hashable {
    case alphaFlattened, firstFrameOnly, svgRasterizedInPDF, hdrToneMapped
    case longGIF(seconds: Int)
    /// The content was another format than the extension said; it was converted as this one.
    case sniffed(FormatID)
    /// A PDF locked with a password PDFKit, and so Preview on this Mac, cannot use; qpdf and other readers
    /// can. Planned for a password that is not ASCII, taken back when PDFKit opens the output after all.
    case passwordNotForPreview
    /// A locked input was opened with its password and converted to a format that holds none.
    case passwordRemoved
    /// A merge keeps the accessibility tags of its first file only.
    case tagsNotKept
    /// A PDF with form fields, tags, attachments or scripts was compressed with a level that redraws it.
    case lossyOnForms
    /// A PDF with a field for a digital signature was written anew, and a signature covers the exact bytes of its file.
    case signaturesBroken
    /// Something a split's parts show could not be read, so they keep whatever it might use, and that may belong to
    /// other pages. `parts` counts from 1 and names the first few of `count`.
    case partsHoldMore(parts: [Int], count: Int)
}

public enum PlanError: Error, Equatable, Sendable {
    case noStages, countMismatch, badWeights, noFrames, badQuality, badMethod, badScale
}

/// A pure, Codable plan: stages with progress weights and one scheduler lane each, the output
/// format and the hidden staged file it writes. Invariant: at least one stage; stages, weights and lanes line up;
/// weights are finite, positive and sum to 1.
public struct ExecutionPlan: Sendable, Codable, Equatable {
    static let weightTolerance = 1e-9

    public let engine: EngineID
    public let stages: [Stage]
    public let stageWeights: [Double]
    public let lanes: [Lane]
    public let outputFormat: FormatID
    public let stagedFile: URL
    public let notes: [PlanNote]

    public init(
        engine: EngineID, stages: [Stage], stageWeights: [Double], lanes: [Lane], outputFormat: FormatID,
        stagedFile: URL, notes: [PlanNote] = []
    ) throws(PlanError) {
        guard !stages.isEmpty else { throw .noStages }
        guard stageWeights.count == stages.count, lanes.count == stages.count else { throw .countMismatch }
        let positive = stageWeights.allSatisfy { $0.isFinite && $0 > 0 }
        guard positive, abs(stageWeights.reduce(0, +) - 1) <= Self.weightTolerance else { throw .badWeights }
        self.engine = engine
        self.stages = stages
        self.stageWeights = stageWeights
        self.lanes = lanes
        self.outputFormat = outputFormat
        self.stagedFile = stagedFile
        self.notes = notes
    }

    /// Job fraction when `stage` (0-based) is `fraction` done: earlier stages count in full.
    public func overallFraction(stage: Int, fraction: Double) -> Double {
        let done = stageWeights.prefix(stage).reduce(0, +)
        return min(1, done + stageWeights[stage] * min(1, max(0, fraction)))
    }
}

extension ExecutionPlan {
    private enum CodingKeys: String, CodingKey {
        case engine, stages, stageWeights, lanes, outputFormat, stagedFile, notes
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        do {
            try self.init(
                engine: c.decode(EngineID.self, forKey: .engine), stages: c.decode([Stage].self, forKey: .stages),
                stageWeights: c.decode([Double].self, forKey: .stageWeights),
                lanes: c.decode([Lane].self, forKey: .lanes),
                outputFormat: c.decode(FormatID.self, forKey: .outputFormat),
                stagedFile: c.decode(URL.self, forKey: .stagedFile), notes: c.decode([PlanNote].self, forKey: .notes))
        } catch let error as PlanError {
            throw DecodingError.dataCorrupted(
                .init(codingPath: c.codingPath, debugDescription: "Invalid plan", underlyingError: error))
        }
    }
}
