/// A PDF tool job. Like `ProtectSpec` it holds no password: those travel beside the job, in its own
/// requests only.
public enum PDFToolSpec: Sendable, Hashable, Codable {
    /// The job's input is the first file, and its bookmarks and details are kept; `others` follow in order.
    case merge(others: [InputItem])
    case split(SplitMode)
    case compress(CompressLevel)

    /// How many PDFs one merge takes, the first one included.
    public static let mergeInputs = 2...100
}

/// How hard Compress PDF works.
public enum CompressLevel: Sendable, Hashable, Codable {
    /// Nothing in the file looks or works differently.
    case lossless
    case light, balanced, strong
    /// The best quality that is at most this many bytes.
    case fitUnder(bytes: Int64)

    /// The sizes `fitUnder` takes: 1 KB to the largest PDF Zivlet opens.
    public static let fitBytes: ClosedRange<Int64> = 1_000...512_000_000
}

/// What a PDF tool needs that a file's restrictions deny without its owner password.
public enum PDFPermissionNeed: String, Sendable, Hashable, Codable {
    /// Taking pages apart (Split).
    case assemble
    /// Copying text and images (PDF to pictures and text).
    case extract
    /// Everything: the output keeps no restriction (Merge).
    case allPermissions
}
