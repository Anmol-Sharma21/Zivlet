import Foundation
import ZivletCore
import ZivletEngineKit

extension ConversionService {
    /// How large a picture is as it shows, read in the worker by planning a conversion that never runs
    /// (`zivlet info`). `scratch` is a private folder for the plan's empty staging folder.
    public func imageSize(of file: URL, format: FormatID, scratch: URL) async throws(JobError) -> PixelSize {
        guard let worker, case .worker(let connection, _) = await worker.choice() else {
            throw .engineMissing(.worker)
        }
        let target: FormatID = format == .png ? .jpg : .png
        let plan = factory.with(outputFolders: [file: scratch]).requests(for: [file], target: target)
        if let refused = plan.rejections.first { throw refused.error }
        guard let request = plan.requests.first else { throw .unsupportedInput(.unreadable) }
        let publisher = Publisher()
        let workspace = try publisher.claimStaging(for: request)
        let planned: Result<ExecutionPlan, JobError>
        do {
            planned = .success(try await connection.prepare(request, workspace: workspace, secrets: nil))
        } catch {
            planned = .failure(error)
        }
        try publisher.discard(workspace)
        for case .image(let spec) in try planned.get().stages { return spec.expectedSize }
        throw .unsupportedInput(.unreadable)
    }
}
