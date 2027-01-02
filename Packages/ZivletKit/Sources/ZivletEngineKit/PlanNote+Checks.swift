/// What the app accepts of the notes a worker sends. A note it would not write is a fault of the worker, so the whole
/// answer is refused: dropping it could hide that a split's parts hold more than their pages.
extension PlanNote {
    /// How many parts `partsHoldMore` names; a longer list would say less than how many there are.
    public static let mostPartsNamed = 3

    /// Notes only a run can make, not its plan: one of each kind, about parts the output has.
    public static func areFindings(_ notes: [PlanNote], itemCount: Int?) -> Bool {
        notes.allSatisfy { $0.isFinding(itemCount: itemCount) } && areOfDifferentKinds(notes)
    }

    /// Notes a plan can have: one of each kind, and nothing only a run can find.
    public static func arePlanned(_ notes: [PlanNote]) -> Bool {
        notes.allSatisfy { $0.kind != .partsHoldMore } && areOfDifferentKinds(notes)
    }

    private func isFinding(itemCount: Int?) -> Bool {
        guard case .partsHoldMore(let parts, let count) = self, let itemCount, count > 0, count <= itemCount else {
            return false
        }
        let isSorted = zip(parts, parts.dropFirst()).allSatisfy { $0 < $1 }
        return !parts.isEmpty && parts.count <= min(Self.mostPartsNamed, count) && isSorted
            && parts.allSatisfy { $0 >= 1 && $0 <= itemCount }
    }

    private static func areOfDifferentKinds(_ notes: [PlanNote]) -> Bool {
        notes.count <= Kind.allCases.count && Set(notes.map(\.kind)).count == notes.count
    }

    private enum Kind: CaseIterable {
        case alphaFlattened, firstFrameOnly, svgRasterizedInPDF, hdrToneMapped, longGIF, sniffed, passwordNotForPreview,
            passwordRemoved, tagsNotKept, lossyOnForms, signaturesBroken, partsHoldMore
    }

    private var kind: Kind {
        switch self {
        case .alphaFlattened: .alphaFlattened
        case .firstFrameOnly: .firstFrameOnly
        case .svgRasterizedInPDF: .svgRasterizedInPDF
        case .hdrToneMapped: .hdrToneMapped
        case .longGIF: .longGIF
        case .sniffed: .sniffed
        case .passwordNotForPreview: .passwordNotForPreview
        case .passwordRemoved: .passwordRemoved
        case .tagsNotKept: .tagsNotKept
        case .lossyOnForms: .lossyOnForms
        case .signaturesBroken: .signaturesBroken
        case .partsHoldMore: .partsHoldMore
        }
    }
}
