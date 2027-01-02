import Foundation
import ZivletCore
import ZivletEngineKit

/// The files and folders a request needs in the worker.
public struct RequestAccess: Sendable, Equatable {
    public static let none = RequestAccess()

    /// Inputs: files, or whole folders. Only ever read.
    public let reads: [URL]
    /// The staged file of the job; the worker may write in its folder.
    public let stagedFile: URL?
    /// The engine keeps a private copy of its input (`PrivateInput`), which may lie in the temporary folder.
    public let keepsInput: Bool

    public init(reads: [URL] = [], stagedFile: URL? = nil, keepsInput: Bool = false) {
        self.reads = reads
        self.stagedFile = stagedFile
        self.keepsInput = keepsInput
    }
}

extension ExecutionPlan {
    /// Every file the plan's stages read in the worker. A new kind of stage must name its files here.
    public var workerSources: [URL] {
        stages.flatMap { stage -> [URL] in
            switch stage {
            case .ffmpeg: []
            case .image(let spec): [spec.source]
            case .office(let stage): [stage.source]
            case .archive(let stage): [stage.source] + stage.volumes
            case .pdf, .pdfMerge, .pdfSplit, .pdfCompress, .pdfRender, .pdfText: stage.pdfSources
            }
        }
    }
}

extension JobRequest {
    /// Whether the engine keeps a private copy of the input while the job runs. The app's own request says
    /// so, never the worker's plan.
    public var keepsInput: Bool {
        guard case .protect = operation else { return false }
        return ProtectFamily(format: input.format) == .office
    }
}
