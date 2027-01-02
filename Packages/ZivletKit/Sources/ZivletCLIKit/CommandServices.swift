import EngineMedia
import Foundation
import ZivletCore
import ZivletRuntime

/// The app's own services, as the commands use them. Made when a command first needs one, so that `--help` and a
/// mistyped command start nothing.
struct CommandServices: Sendable {
    let conversions: ConversionService
    let text: TextService
    let codes: CodeService
    /// A sound or a video, read by the sandboxed helper.
    let inspectMedia: @Sendable (URL, FormatID) async -> Result<MediaInfo, JobError>
    /// The person's choice in Settings.
    let textLanguages: @Sendable () async -> TextLanguageChoice
}
