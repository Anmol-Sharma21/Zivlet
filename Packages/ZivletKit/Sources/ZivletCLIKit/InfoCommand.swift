import EngineMedia
import Foundation
import ZivletCore
import ZivletEngineKit
import ZivletIPC
import ZivletRuntime

/// What a file is, without changing anything: PDFs, Office files and pictures are opened by the worker, sounds and
/// videos by the sandboxed helper.
struct InfoCommand: Sendable {
    let typed: String
    let context: CommandContext

    /// The facts in the order a person reads them: a label, and the JSON key and value.
    struct Fact: Sendable, Equatable {
        let label: String
        let text: String
        let key: String
        let json: JSONValue
    }

    func run() async -> Result<[Fact], RefusedInput> {
        switch context.resolve(typed, for: .info) {
        case .failure(let problem): return .failure(problem)
        case .success(let file):
            guard let format = FormatRegistry.standard.formatID(fileName: file.url.lastPathComponent) else {
                return .failure(.unknownKind)
            }
            do {
                return .success(Self.basics(file, format) + (try await details(file.url, format)))
            } catch {
                return .failure(
                    RefusedInput(message: JobErrorCopy.copy(for: error).message, isUnsupported: false))
            }
        }
    }

    private static func basics(_ file: InputFile, _ format: FormatID) -> [Fact] {
        let size = (try? file.url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        let name = FormatRegistry.standard.format(format).canonicalExtension
        return [
            Fact(label: "Type", text: name.uppercased(), key: "format", json: .string(name)),
            Fact(
                label: "Size", text: ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file),
                key: "bytes", json: .integer(Int64(size))),
        ]
    }

    private func details(_ url: URL, _ format: FormatID) async throws(JobError) -> [Fact] {
        switch FormatRegistry.standard.format(format).category {
        case _ where format == .pdf: try await pdf(url)
        case _ where ProtectFamily(format: format) == .office: try await office(url)
        case _ where ProtectFamily(format: format) == .zip: try await zip(url)
        case .raster: try await picture(url, format)
        case .audio, .video, .gif: try await Self.media(context.services.inspectMedia(url, format).get())
        default: []
        }
    }

    private func picture(_ url: URL, _ format: FormatID) async throws(JobError) -> [Fact] {
        let scratch = try context.scratch.url()
        let size = try await context.services.conversions.imageSize(of: url, format: format, scratch: scratch)
        return Self.pixels(size.width, size.height)
    }

    private func pdf(_ url: URL) async throws(JobError) -> [Fact] {
        switch await context.services.conversions.inspectPDFs([url]).first {
        case .read(let facts) where facts.opensWithoutPassword:
            let pages = Fact(
                label: "Pages", text: String(facts.pageCount), key: "pages", json: .integer(Int64(facts.pageCount)))
            return [pages, Self.locked(false)]
        case .read, .refused(.passwordRequired): return [Self.locked(true)]
        case .refused(let error): throw error
        case nil: throw .unsupportedInput(.unreadable)
        }
    }

    private func office(_ url: URL) async throws(JobError) -> [Fact] {
        switch await context.services.conversions.inspectLocks([url]).first {
        case .plain: return [Self.locked(false)]
        case .locked: return [Self.locked(true)]
        case .refused(let error): throw error
        case nil: throw .unsupportedInput(.unreadable)
        }
    }

    private func zip(_ url: URL) async throws(JobError) -> [Fact] {
        switch await context.services.conversions.inspectArchives([url]).first {
        case .read(let facts) where facts.weakCount > 0:
            let weak = Fact(label: "Encryption", text: "ZipCrypto (weak)", key: "weakEncryption", json: .bool(true))
            return [Self.locked(true), weak]
        case .read(let facts): return [Self.locked(facts.isLocked)]
        case .refused(let error): throw error
        case nil: throw .unsupportedInput(.unreadable)
        }
    }

    private static func media(_ info: MediaInfo) -> [Fact] {
        let length = info.durationMicros.map { micros in
            let seconds = Double(micros / 1_000) / 1_000
            return Fact(label: "Length", text: "\(seconds) seconds", key: "duration", json: .number(seconds))
        }
        let picture = info.primaryVideo.flatMap { stream in
            stream.width.flatMap { width in stream.height.map { pixels(width, $0) } }
        }
        let codecs = info.streams.map { $0.kind.rawValue + " " + $0.codec }.joined(separator: ", ")
        let streams = Fact(
            label: "Streams", text: codecs, key: "streams", json: .array(info.streams.map(stream)))
        return [length].compactMap(\.self) + (picture ?? []) + [streams]
    }

    private static func stream(_ stream: StreamInfo) -> JSONValue {
        let numbers: [(String, Int?)] = [
            ("width", stream.width), ("height", stream.height), ("channels", stream.channels),
            ("sampleRate", stream.sampleRate),
        ]
        let known = numbers.compactMap { key, value in value.map { (key, JSONValue.integer(Int64($0))) } }
        return .object(
            Dictionary(uniqueKeysWithValues: known).merging([
                "kind": .string(stream.kind.rawValue), "codec": .string(stream.codec),
            ]) { $1 })
    }

    private static func pixels(_ width: Int, _ height: Int) -> [Fact] {
        [
            Fact(label: "Size in pixels", text: "\(width) x \(height)", key: "width", json: .integer(Int64(width))),
            Fact(label: "", text: "", key: "height", json: .integer(Int64(height))),
        ]
    }

    private static func locked(_ isLocked: Bool) -> Fact {
        Fact(label: "Needs a password", text: isLocked ? "yes" : "no", key: "locked", json: .bool(isLocked))
    }
}
