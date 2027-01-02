import ZivletCore

/// What the LOCK · UNLOCK slice says once the files' hints are in.
public struct ProtectLabel: Sendable, Equatable {
    public let label: String
    /// "1 of 3": how many of the files are locked, when only some are.
    public let badge: String?

    public init(label: String, badge: String?) {
        self.label = label
        self.badge = badge
    }

    /// Nil keeps the label the slice has: one file that could be either means the tool could do either.
    public static func make(
        _ hints: [EncryptionHint], provisional: String = ToolCatalog.standard.spec(.protect).wheelLabel
    ) -> ProtectLabel? {
        guard !hints.isEmpty, !hints.contains(.unknown) else { return nil }
        let locked = hints.count { $0 == .encrypted }
        switch locked {
        case 0: return ProtectLabel(label: "LOCK", badge: nil)
        case hints.count: return ProtectLabel(label: "UNLOCK", badge: nil)
        default: return ProtectLabel(label: provisional, badge: "\(locked) of \(hints.count)")
        }
    }
}

extension WheelSlice {
    fileprivate func labelling(_ label: ProtectLabel) -> WheelSlice {
        guard target == .tool(.protect) else { return self }
        return WheelSlice(id: id, label: label.label, symbolName: symbolName, target: target, badge: label.badge)
    }
}

extension WheelContent {
    public var hasProtect: Bool { slices.contains { $0.target == .tool(.protect) } }

    /// The same slices in the same places; only LOCK · UNLOCK's words change.
    public func labelling(_ label: ProtectLabel) -> WheelContent {
        guard case .slices(let slices) = self else { return self }
        return .slices(slices.map { $0.labelling(label) })
    }
}

extension WheelModel {
    public func labelling(_ label: ProtectLabel) -> WheelModel {
        WheelModel(
            mode: mode, content: content.labelling(label), idleHubLabel: idleHubLabel, hubIsCompact: hubIsCompact,
            highlighted: highlighted)
    }
}
