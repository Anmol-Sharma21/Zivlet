/// Encoder quality ladder step shared by every engine: small = Compact, standard = Balanced,
/// best = High.
public enum QualityTier: String, CaseIterable, Sendable, Codable {
    case small, standard, best
}
