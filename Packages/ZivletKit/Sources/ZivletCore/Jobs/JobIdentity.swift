import Foundation

/// One job: one input converted to one output.
public struct JobID: Hashable, Codable, Sendable, CustomStringConvertible {
    public let raw: UUID

    public init(_ raw: UUID = UUID()) { self.raw = raw }

    public var description: String { raw.uuidString.lowercased() }
}

/// The jobs submitted by one drop or one call; the HUD shows one batch.
public struct BatchID: Hashable, Codable, Sendable, CustomStringConvertible {
    public let raw: UUID

    public init(_ raw: UUID = UUID()) { self.raw = raw }

    public var description: String { raw.uuidString.lowercased() }
}

/// The engine that runs a plan. M3 ships the ffmpeg media engine and the ImageIO image engine; `worker`
/// names the out-of-process worker that hosts engines, for damage and crash reports; `vision` is text
/// recognition, which runs only in the worker; `pdf` is qpdf, which also runs only in the worker, so
/// the in-process fallback never hosts it.
public enum EngineID: String, CaseIterable, Codable, Sendable {
    case media, image, worker, vision, pdf
}
