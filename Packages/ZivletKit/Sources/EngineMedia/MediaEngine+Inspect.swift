import Foundation
import ZivletCore

extension MediaEngine {
    /// What a sound, a video or a GIF is, read by the sandboxed ffprobe as at the start of a conversion
    /// (`zivlet info`).
    public func inspect(_ url: URL, format: FormatID) async throws(JobError) -> MediaInfo {
        try await probe(url, format: format, tools: toolbox.locateChecked())
    }
}
