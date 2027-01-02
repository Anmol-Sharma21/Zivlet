import Darwin
import Foundation
import ZivletCore
import ZivletEngineKit

/// A dropped item that never became a job, with the reason.
public struct RequestRejection: Sendable, Equatable {
    public let url: URL
    public let error: JobError

    public init(url: URL, error: JobError) {
        self.url = url
        self.error = error
    }
}

public struct RequestPlan: Sendable, Equatable {
    public let requests: [JobRequest]
    public let rejections: [RequestRejection]

    public init(requests: [JobRequest], rejections: [RequestRejection]) {
        self.requests = requests
        self.rejections = rejections
    }
}

/// Dropped URLs → validated job requests. The boundary check for drops: each URL
/// must be a regular local file (not a symlink, FIFO or folder) with a known extension, a catalog pair to `target`
/// and content that agrees. Outputs go beside the original, or into `fallbackFolder` (Downloads) when that folder is
/// not writable. A chosen fallback folder that is gone or read-only now (an unplugged drive) gives way to `downloads`;
/// settings keep it.
public struct JobRequestFactory: Sendable {
    let fallbackFolder: URL
    let downloads: URL
    let registry: FormatRegistry
    let catalog: ConversionCatalog
    /// Files whose results go into a folder that was asked for, whatever their own folder is.
    let outputFolders: [URL: URL]

    public init(
        fallbackFolder: URL = URL.downloadsDirectory, downloads: URL = URL.downloadsDirectory,
        registry: FormatRegistry = .standard, catalog: ConversionCatalog = .standard, outputFolders: [URL: URL] = [:]
    ) {
        self.outputFolders = outputFolders
        self.fallbackFolder = fallbackFolder
        self.downloads = downloads
        self.registry = registry
        self.catalog = catalog
    }

    /// A copy that sends read-only-folder outputs to `fallbackFolder`.
    public func with(fallbackFolder: URL) -> JobRequestFactory {
        JobRequestFactory(
            fallbackFolder: fallbackFolder, downloads: downloads, registry: registry, catalog: catalog,
            outputFolders: outputFolders)
    }

    /// A copy that saves the results of these files in the folders they are given.
    public func with(outputFolders: [URL: URL]) -> JobRequestFactory {
        JobRequestFactory(
            fallbackFolder: fallbackFolder, downloads: downloads, registry: registry, catalog: catalog,
            outputFolders: outputFolders)
    }

    /// `languages` are for the PDFs that become text; no other request has them.
    public func requests(for urls: [URL], target: FormatID, languages: [String] = []) -> RequestPlan {
        var requests: [JobRequest] = []
        var rejections: [RequestRejection] = []
        for url in urls {
            switch request(for: url, target: target, languages: languages) {
            case .success(let request): requests.append(request)
            case .failure(let error): rejections.append(RequestRejection(url: url, error: error))
            }
        }
        return RequestPlan(requests: requests, rejections: rejections)
    }

    /// Regular file → known extension → catalog pair → content (the sniffed type wins) → request.
    private func request(
        for url: URL, target: FormatID, languages: [String]
    ) -> Result<JobRequest, JobError> {
        Result { () throws(JobError) -> JobRequest in
            let header = try InputHeader.read(url)
            guard let named = registry.formatID(fileName: url.lastPathComponent) else {
                throw .unsupportedInput(.unknownFormat)
            }
            guard catalog.canConvert(named, to: target) else { throw .pairNotSupported(named, target) }
            let verdict = try ContentAdmission.resolve(
                named: named, header: header.bytes, target: target, catalog: catalog)
            if verdict.format == .pdf { try PDFLimits.check(inputBytes: header.byteCount) }
            let input = try InputItem(
                url: url, format: verdict.format, byteCount: header.byteCount,
                quarantine: Publisher.quarantine(of: url), namedFormat: verdict.isSniffed ? named : nil)
            return try JobRequest(
                input: input, operation: .convert(target), destination: destination(for: url),
                recognitionLanguages: JobRequest.readsText(from: verdict.format, .convert(target)) ? languages : [],
                catalog: catalog)
        }
    }

    /// LOCK · UNLOCK's requests: a regular file of a lockable family, whose content agrees,
    /// within that family's size limit.
    public func protectRequests(for urls: [URL], spec: ProtectSpec) -> RequestPlan {
        var requests: [JobRequest] = []
        var rejections: [RequestRejection] = []
        for url in urls {
            switch protectRequest(for: url, spec: spec) {
            case .success(let request): requests.append(request)
            case .failure(let error): rejections.append(RequestRejection(url: url, error: error))
            }
        }
        return RequestPlan(requests: requests, rejections: rejections)
    }

    private func protectRequest(for url: URL, spec: ProtectSpec) -> Result<JobRequest, JobError> {
        Result { () throws(JobError) -> JobRequest in
            let header = try InputHeader.read(url)
            guard let named = registry.formatID(fileName: url.lastPathComponent) else {
                throw .unsupportedInput(.unknownFormat)
            }
            guard let family = ProtectFamily(format: named) else { throw .pairNotSupported(named, .pdf) }
            try Self.check(header, as: family)
            let input = try InputItem(
                url: url, format: named, byteCount: header.byteCount, quarantine: Publisher.quarantine(of: url))
            return try JobRequest(input: input, operation: .protect(spec), destination: destination(for: url))
        }
    }

    /// The PDF tools' requests: one job per file for split and compress; for a merge one job with the
    /// first file as its input and the rest, in order, as its others (the spec's own are not read). A merge with a
    /// file that is no PDF runs nothing: without that file it would not be the merge that was asked for.
    public func pdfToolRequests(for urls: [URL], spec: PDFToolSpec) -> RequestPlan {
        guard case .merge = spec else {
            return Self.plan(urls.map { url in (url, pdfInput(for: url).flatMap { request(spec, $0) }) })
        }
        let inputs = urls.map { ($0, pdfInput(for: $0)) }
        let items = inputs.compactMap { try? $0.1.get() }
        guard let first = items.first, items.count == urls.count else {
            return RequestPlan(requests: [], rejections: Self.rejections(inputs))
        }
        return Self.plan([(first.url, request(.merge(others: Array(items.dropFirst())), first))])
    }

    private func request(_ spec: PDFToolSpec, _ input: InputItem) -> Result<JobRequest, JobError> {
        Result { () throws(JobError) -> JobRequest in
            try JobRequest(input: input, operation: .pdfTool(spec), destination: destination(for: input.url))
        }
    }

    private func pdfInput(for url: URL) -> Result<InputItem, JobError> {
        Result { () throws(JobError) -> InputItem in
            let header = try InputHeader.read(url)
            guard let named = registry.formatID(fileName: url.lastPathComponent) else {
                throw .unsupportedInput(.unknownFormat)
            }
            guard named == .pdf else { throw .pairNotSupported(named, .pdf) }
            try Self.check(header, as: .pdf)
            return try InputItem(
                url: url, format: named, byteCount: header.byteCount, quarantine: Publisher.quarantine(of: url))
        }
    }

    private static func plan(_ results: [(URL, Result<JobRequest, JobError>)]) -> RequestPlan {
        RequestPlan(requests: results.compactMap { try? $0.1.get() }, rejections: rejections(results))
    }

    private static func rejections<Value>(_ results: [(URL, Result<Value, JobError>)]) -> [RequestRejection] {
        results.compactMap { url, result in
            guard case .failure(let error) = result else { return nil }
            return RequestRejection(url: url, error: error)
        }
    }

    /// The content belongs to the family.
    private static func check(_ header: InputHeader, as family: ProtectFamily) throws(JobError) {
        switch family {
        case .pdf:
            guard header.bytes.range(of: pdfMagic) != nil else { throw .unsupportedInput(.contentMismatch) }
            try PDFLimits.check(inputBytes: header.byteCount)
        case .office: try OfficeFileLimits.check(header.bytes, byteCount: header.byteCount)
        case .zip: guard zipMarks.contains(header.bytes.prefix(4)) else { throw .unsupportedInput(.contentMismatch) }
        }
    }

    /// A PDF's header may follow a little junk, so it is looked for anywhere in the bytes read.
    static let pdfMagic = Data("%PDF".utf8)
    /// A ZIP starts with its first file, with its end when it is empty, or with the mark of a ZIP in parts.
    private static let zipMarks: Set<Data> = [
        Data([0x50, 0x4B, 3, 4]), Data([0x50, 0x4B, 5, 6]), Data([0x50, 0x4B, 7, 8]),
    ]

    /// A folder that was asked for is taken as it is: if it cannot be used, the job says so.
    func destination(for url: URL) -> URL {
        if let folder = outputFolders[url] { return folder }
        let folder = url.deletingLastPathComponent()
        if Self.isWritableFolder(folder) { return folder }
        return Self.isWritableFolder(fallbackFolder) ? fallbackFolder : downloads
    }

    static func isWritableFolder(_ url: URL) -> Bool {
        var info = stat()
        return stat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR && access(url.path, W_OK) == 0
    }

}
