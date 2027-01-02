import Foundation
import ZivletCore
import os

/// One dragged file, as far as its name tells.
public struct ProbeItem: Sendable, Equatable {
    public let url: URL
    public let format: FormatID?

    public init(url: URL, format: FormatID?) {
        self.url = url
        self.format = format
    }
}

/// Reads whether dragged files are locked, so LOCK · UNLOCK can say which. Every item passes the policy
/// before any is touched, and every item's facts before any is read: one that stays unknown leaves the label as it
/// is, so the others are not worth reading.
public struct ProtectLabelProbe: Sendable {
    /// More files than this keep the label they have.
    public static let maxItems = 16
    static let signpostName: StaticString = "protect label"

    private let policy: PreDropProbePolicy
    private let reader: any ProbeFileReading
    private let signposter = OSSignposter(subsystem: "app.zivlet.Zivlet", category: "wheel")

    public init(policy: PreDropProbePolicy, reader: any ProbeFileReading) {
        self.policy = policy
        self.reader = reader
    }

    /// For the user who is logged in.
    public static func system(
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> ProtectLabelProbe {
        ProtectLabelProbe(policy: PreDropProbePolicy(home: home), reader: SystemProbeReader(home: home))
    }

    /// One hint per item, or nil when any cannot be known. Runs off the caller's actor.
    @concurrent
    public func hints(for items: [ProbeItem]) async -> [EncryptionHint]? {
        guard !items.isEmpty, items.count <= Self.maxItems, items.allSatisfy(mayBeTouched) else { return nil }
        let interval = signposter.beginInterval(Self.signpostName, id: signposter.makeSignpostID())
        defer { signposter.endInterval(Self.signpostName, interval) }
        for item in items {
            guard !Task.isCancelled, let facts = reader.facts(of: item.url), PreDropProbePolicy.allows(facts)
            else { return nil }
        }
        var hints: [EncryptionHint] = []
        for item in items {
            guard !Task.isCancelled, let hint = hint(for: item), hint != .unknown else { return nil }
            hints.append(hint)
        }
        return hints
    }

    private func mayBeTouched(_ item: ProbeItem) -> Bool {
        item.format.flatMap(EncryptionHint.window) != nil && policy.allowsPath(item.url)
    }

    private func hint(for item: ProbeItem) -> EncryptionHint? {
        guard let format = item.format, let window = EncryptionHint.window(for: format),
            let bytes = reader.read(item.url, head: window.head, tail: window.tail)
        else { return nil }
        return EncryptionHint.read(format, head: bytes.head, tail: bytes.tail, size: bytes.size)
    }
}
