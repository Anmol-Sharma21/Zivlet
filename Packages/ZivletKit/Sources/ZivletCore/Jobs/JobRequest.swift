import Foundation

/// One local input file. Invariant: a file URL with a safe absolute path that names a file, and a
/// non-negative size. `quarantine` is the source's `com.apple.quarantine` value, copied onto outputs.
/// `format` is what the file is converted as; `namedFormat` is the extension's format when the content said
/// otherwise (the sniffed type wins), nil when they agree.
public struct InputItem: Sendable, Hashable, Codable {
    public let url: URL
    public let format: FormatID
    public let byteCount: Int64
    public let quarantine: Data?
    public let namedFormat: FormatID?

    public init(
        url: URL, format: FormatID, byteCount: Int64, quarantine: Data? = nil, namedFormat: FormatID? = nil
    ) throws(JobError) {
        guard url.isFileURL, PathRules.isSafeAbsolute(url.path), !url.lastPathComponent.isEmpty,
            url.path != "/", byteCount >= 0, namedFormat != format
        else { throw .unsupportedInput(.notAFile) }
        self.url = url
        self.format = format
        self.byteCount = byteCount
        self.quarantine = quarantine
        self.namedFormat = namedFormat
    }

    public var fileName: String { url.lastPathComponent }
}

/// What a job does: a conversion, LOCK · UNLOCK, a PDF tool, or EXTRACT.
public enum JobOperation: Sendable, Hashable, Codable {
    case convert(FormatID)
    case protect(ProtectSpec)
    case pdfTool(PDFToolSpec)
    case extract(ExtractSpec)
}

/// An immutable job request (one input per job but for a merge, a resolved destination
/// folder). Invariant: a conversion's pair is in the conversion catalog, a tool's inputs are formats the tool accepts
/// and as many as it takes, and the destination is a safe absolute folder path.
public struct JobRequest: Sendable, Hashable, Codable {
    public let id: JobID
    public let input: InputItem
    public let operation: JobOperation
    public let destination: URL
    /// The BCP 47 identifiers a PDF's pages without text are recognised in, the first one first; only a conversion of
    /// a PDF to text has them.
    public let recognitionLanguages: [String]

    public static let maximumLanguages = 4

    public init(
        id: JobID = JobID(), input: InputItem, operation: JobOperation, destination: URL,
        recognitionLanguages: [String] = [], catalog: ConversionCatalog = .standard, tools: ToolCatalog = .standard
    ) throws(JobError) {
        guard destination.isFileURL, PathRules.isSafeAbsolute(destination.path) else { throw .invalidDestination }
        let request = Self(unchecked: id, input, operation, destination, recognitionLanguages)
        guard let refused = request.inputs.first(where: { !request.accepts($0, catalog, tools) }) else {
            if case .pdfTool(let spec) = operation { try Self.check(spec) }
            guard recognitionLanguages.isEmpty || request.takesLanguages else {
                throw .internalInvariant("Only a PDF read as text takes 1 to \(Self.maximumLanguages) languages.")
            }
            if case .extract(let spec) = operation { try Self.check(spec, of: input) }
            self = request
            return
        }
        throw .pairNotSupported(refused.format, request.target)
    }

    /// A conversion by the conversion catalog; LOCK · UNLOCK by the formats its spec accepts; a PDF tool takes PDFs.
    private func accepts(_ item: InputItem, _ catalog: ConversionCatalog, _ tools: ToolCatalog) -> Bool {
        switch operation {
        case .convert(let format): catalog.canConvert(item.format, to: format)
        case .protect: tools.spec(.protect).accepts?.contains(item.format) == true
        case .pdfTool: item.format == .pdf
        case .extract: ExtractSpec.formats.contains(item.format)
        }
    }

    private var takesLanguages: Bool {
        Self.readsText(from: input.format, operation) && recognitionLanguages.count <= Self.maximumLanguages
    }

    /// Whether the job reads a PDF's pages as text, and so may recognise some of them.
    public static func readsText(from source: FormatID, _ operation: JobOperation) -> Bool {
        guard source == .pdf, case .convert(let target) = operation else { return false }
        return target == .txt || target == .md
    }

    private static func check(_ spec: PDFToolSpec) throws(JobError) {
        switch spec {
        case .merge(let others):
            guard PDFToolSpec.mergeInputs.contains(others.count + 1) else { throw .unsupportedInput(.inputCount) }
        case .compress(.fitUnder(let bytes)):
            guard CompressLevel.fitBytes.contains(bytes) else {
                throw .internalInvariant("A size to fit under must be 1 KB to 512 MB.")
            }
        case .split, .compress: return
        }
    }

    /// Only RAR sets have volumes here.
    private static func check(_ spec: ExtractSpec, of input: InputItem) throws(JobError) {
        guard !spec.volumes.isEmpty else { return }
        guard spec.volumes.count < ExtractSpec.maxVolumes else { throw .unsupportedInput(.tooLarge) }
        guard ([input] + spec.volumes).allSatisfy({ $0.format == .rar }) else {
            throw .internalInvariant("Only a RAR set has volumes.")
        }
    }

    private init(
        unchecked id: JobID, _ input: InputItem, _ operation: JobOperation, _ destination: URL, _ languages: [String]
    ) {
        self.id = id
        self.input = input
        self.operation = operation
        self.destination = destination
        recognitionLanguages = languages
    }

    public var target: FormatID {
        switch operation {
        case .convert(let format): format
        case .protect: input.format
        case .pdfTool: .pdf
        case .extract: input.format
        }
    }

    /// Every file the job reads: its input, then a merge's others or a set's volumes in order.
    public var inputs: [InputItem] {
        switch operation {
        case .pdfTool(.merge(let others)): [input] + others
        case .extract(let spec): [input] + spec.volumes
        case .convert, .protect, .pdfTool: [input]
        }
    }

    /// Only such a job makes a tree of folders.
    public var isExtraction: Bool {
        guard case .extract = operation else { return false }
        return true
    }

    /// The quarantine the output gets: the first input's that has one (propagated, never lost).
    public var quarantine: Data? { inputs.lazy.compactMap(\.quarantine).first }

    /// The engine key: a conversion's pair, and the input's format on both sides for a protect, PDF tool or extract
    /// job.
    public var pair: ConversionPair { ConversionPair(source: input.format, target: target) }
}

extension InputItem {
    private enum CodingKeys: String, CodingKey { case url, format, byteCount, quarantine, namedFormat }

    /// Decoding is a boundary (worker IPC): it runs the same checks as `init`.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            url: c.decode(URL.self, forKey: .url), format: c.decode(FormatID.self, forKey: .format),
            byteCount: c.decode(Int64.self, forKey: .byteCount),
            quarantine: c.decodeIfPresent(Data.self, forKey: .quarantine),
            namedFormat: c.decodeIfPresent(FormatID.self, forKey: .namedFormat))
    }
}

extension JobRequest {
    private enum CodingKeys: String, CodingKey { case id, input, operation, destination, recognitionLanguages }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        do {
            try self.init(
                id: c.decode(JobID.self, forKey: .id), input: c.decode(InputItem.self, forKey: .input),
                operation: c.decode(JobOperation.self, forKey: .operation),
                destination: c.decode(URL.self, forKey: .destination),
                recognitionLanguages: c.decodeIfPresent([String].self, forKey: .recognitionLanguages) ?? [])
        } catch let error as JobError {
            throw DecodingError.dataCorrupted(
                .init(codingPath: c.codingPath, debugDescription: "Invalid job request", underlyingError: error))
        }
    }
}

/// Path checks shared by inputs and destinations: absolute, no Unicode Cc characters, no ".." component.
enum PathRules {
    static func isSafeAbsolute(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.unicodeScalars.contains { $0.properties.generalCategory == .control }
            && !path.split(separator: "/").contains("..")
    }
}
