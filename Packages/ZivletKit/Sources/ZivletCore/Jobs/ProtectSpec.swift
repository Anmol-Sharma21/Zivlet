/// What a locked PDF may still do without its owner password. Printing, copying and editing are
/// the three choices of the Lock sheet; the engine maps them onto the /P bits.
public struct PDFRestrictions: Sendable, Hashable, Codable {
    public enum Printing: String, Sendable, Hashable, Codable {
        case none, low, full
    }

    public let printing: Printing
    /// Copying text and images (accessibility stays on either way).
    public let copying: Bool
    /// Changing pages, annotating, filling forms and assembling.
    public let editing: Bool

    public init(printing: Printing, copying: Bool, editing: Bool) {
        self.printing = printing
        self.copying = copying
        self.editing = editing
    }

    /// Everything allowed: the same as no restrictions.
    public static let none = PDFRestrictions(printing: .full, copying: true, editing: true)
}

/// How a ZIP is locked. Other formats have one way each.
public enum ZipCipher: String, Sendable, Hashable, Codable {
    case aes256
    /// ZipCrypto, which very old tools need and which can be broken; only ever used when it was asked for.
    case zipCryptoWeak
}

/// A LOCK · UNLOCK job. It holds no password: a job's passwords travel beside it, in its own
/// requests only, so a request can be logged, recorded or retried without one.
public struct ProtectSpec: Sendable, Hashable, Codable {
    public enum Mode: Sendable, Hashable, Codable {
        /// AES-256 with the typed password; restrictions add a separate owner password.
        case lock(PDFRestrictions?)
        case unlock
        /// A new user password; the owner password and restrictions stay when they were known.
        case changePassword

        /// The wire names: no key may read like a password field.
        private enum CodingKeys: String, CodingKey {
            case lock, unlock
            case changePassword = "change"
        }
    }

    public let mode: Mode
    /// Change keeps the input's restrictions and owner password (the typed current password was the owner one).
    public let keepRestrictions: Bool
    /// For a ZIP's Lock and Change only.
    public let cipher: ZipCipher

    public init(mode: Mode, keepRestrictions: Bool = false, cipher: ZipCipher = .aes256) {
        self.mode = mode
        self.keepRestrictions = keepRestrictions
        self.cipher = cipher
    }

    private enum CodingKeys: String, CodingKey {
        case mode, keepRestrictions, cipher
    }

    /// A spec written before there was a choice means AES-256.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            mode: try c.decode(Mode.self, forKey: .mode),
            keepRestrictions: try c.decode(Bool.self, forKey: .keepRestrictions),
            cipher: try c.decodeIfPresent(ZipCipher.self, forKey: .cipher) ?? .aes256)
    }
}
