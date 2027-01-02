import EngineTestSupport
import Foundation
import Testing
import ZivletCore
import ZivletEngineKit

@testable import EngineMedia

@Suite("What a sound or a video is, for zivlet info")
struct MediaInspectTests {
    @Test func theFileIsReadByTheSandboxedHelper() async throws {
        let rig = try MediaRig(probes: ["tone.wav": MediaEngineTests.wav])
        let url = try rig.request("tone.wav", .wav, to: .mp3).input.url
        let info = try await rig.engine.inspect(url, format: .wav)
        #expect(info.durationMicros == 1_000_000 && info.primaryAudio?.sampleRate == 44_100)
        let probe = try #require(rig.runner.requests.last)
        #expect(probe.executable.lastPathComponent == "ffprobe" && probe.sandbox == HelperSandbox(reads: [url]))
    }

    @Test func contentUnderAnotherNameIsRefused() async throws {
        let rig = try MediaRig(probes: ["clip.mp4": ProbeJSON.file("hls", ProbeJSON.h264)])
        let url = try rig.request("clip.mp4", .mp4, to: .mov).input.url
        await #expect(throws: JobError.unsupportedInput(.contentMismatch)) {
            try await rig.engine.inspect(url, format: .mp4)
        }
    }
}
