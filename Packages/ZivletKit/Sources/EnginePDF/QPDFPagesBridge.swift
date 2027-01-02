import CZivletPDF
import Darwin
import Foundation
import ZivletCore

/// Merges, splits and optimises PDFs through the shim. Passwords are lent from their secrets' own
/// buffers. Nothing that exists is overwritten, and a call that throws leaves none of its outputs.
public enum QPDFPagesBridge {
    public struct Input: Sendable, Equatable {
        public let url: URL
        public let password: JobSecret?

        public init(url: URL, password: JobSecret?) {
            self.url = url
            self.password = password
        }
    }

    /// One file of a split: pages counted from 1, in the order they are written.
    public struct Part: Sendable, Equatable {
        public let pages: [Int]
        public let output: URL

        public init(pages: [Int], output: URL) {
            self.pages = pages
            self.output = output
        }
    }

    public enum Optimise: Sendable, Equatable {
        /// Compressed streams stay as they are.
        case keepStreams
        /// Losslessly compressed streams are compressed again, as small as they get.
        case recompress

        fileprivate var shimMode: zv_pdf_optimise_mode {
            switch self {
            case .keepStreams: ZV_PDF_OPTIMISE_KEEP_STREAMS
            case .recompress: ZV_PDF_OPTIMISE_RECOMPRESS
            }
        }
    }

    /// Every page of `inputs`, in order, in one file without encryption.
    public static func merge(
        _ inputs: [Input], limits: QPDFLimits = .standard, to output: URL
    ) throws(PDFEngineError) {
        var shimLimits = limits.shimValue
        let status = withInputs(inputs[...]) { shimInputs in
            withPath(output) { zv_pdf_merge(shimInputs.baseAddress, shimInputs.count, &shimLimits, $0) }
        }
        try PDFEngineError.check(status)
    }

    /// The `parts` of `input`, each with its encryption. `goOn` is called after each with how many are written; the
    /// answer false throws `.stopped`, and no part is left. Returns the parts, counted from 1, that may hold more than
    /// their own pages, because something on those pages cannot be read.
    @discardableResult
    public static func split(
        _ input: Input, limits: QPDFLimits = .standard, into parts: [Part], goOn: (Int) -> Bool = { _ in true }
    ) throws(PDFEngineError) -> [Int] {
        let pages = parts.flatMap(\.pages).map { UInt32(exactly: $0) ?? 0 }
        let ends = parts.reduce(into: [Int]()) { ends, part in ends.append((ends.last ?? 0) + part.pages.count) }
        var holdsMore = [UInt8](repeating: 0, count: parts.count)
        var shimLimits = limits.shimValue
        let status = withInput(input) { shimInput in
            withPaths(parts.map(\.output)) { paths in
                withoutActuallyEscaping(goOn) { goOn in
                    var ask = goOn
                    return withUnsafeMutablePointer(to: &ask) { context in
                        zv_pdf_split(
                            shimInput, &shimLimits, pages, ends, ends.count, paths, &holdsMore,
                            { context, done in
                                context?.assumingMemoryBound(to: ((Int) -> Bool).self).pointee(done) == true ? 1 : 0
                            }, context)
                    }
                }
            }
        }
        try PDFEngineError.check(status)
        return holdsMore.indices.filter { holdsMore[$0] != 0 }.map { $0 + 1 }
    }

    /// `input` written again with nothing lost, its encryption kept; it may come out bigger.
    public static func optimise(
        _ input: Input, limits: QPDFLimits = .standard, mode: Optimise, to output: URL
    ) throws(PDFEngineError) {
        var shimLimits = limits.shimValue
        let status = withInput(input) { shimInput in
            withPath(output) { zv_pdf_optimise(shimInput, &shimLimits, mode.shimMode, $0) }
        }
        try PDFEngineError.check(status)
    }

    /// `content` with the encryption, passwords and permissions of `original`.
    public static func write(
        _ content: Input, like original: Input, limits: QPDFLimits = .standard, to output: URL
    ) throws(PDFEngineError) {
        var shimLimits = limits.shimValue
        let status = withInput(original) { shimInput in
            withInput(content) { shimContent in
                withPath(output) { zv_pdf_write_like(shimContent, shimInput, &shimLimits, $0) }
            }
        }
        try PDFEngineError.check(status)
    }

    // MARK: Lending

    private static func withPath(_ url: URL, _ body: (UnsafePointer<CChar>) -> zv_pdf_status) -> zv_pdf_status {
        url.withUnsafeFileSystemRepresentation { path in path.map(body) ?? ZV_PDF_IO }
    }

    private static func withInput(
        _ input: Input, _ body: (UnsafePointer<zv_pdf_input>) -> zv_pdf_status
    ) -> zv_pdf_status {
        ShimCall.status(input.url, input.password) { path, bytes in
            var shimInput = zv_pdf_input(path: path, password: bytes.pointer, password_length: bytes.count)
            return body(&shimInput)
        }
    }

    /// Each input's path and password stay lent, one inside the other, until `body` has run with all of them.
    private static func withInputs(
        _ inputs: ArraySlice<Input>, lent: [zv_pdf_input] = [],
        _ body: (UnsafeBufferPointer<zv_pdf_input>) -> zv_pdf_status
    ) -> zv_pdf_status {
        guard let first = inputs.first else { return lent.withUnsafeBufferPointer(body) }
        return withInput(first) { withInputs(inputs.dropFirst(), lent: lent + [$0.pointee], body) }
    }

    /// The paths as C strings of their own, freed when `body` ends.
    private static func withPaths(
        _ urls: [URL], _ body: (UnsafePointer<UnsafePointer<CChar>?>?) -> zv_pdf_status
    ) -> zv_pdf_status {
        let copies = urls.map { url in url.withUnsafeFileSystemRepresentation { $0.flatMap { strdup($0) } } }
        defer { copies.forEach { free($0) } }
        guard copies.allSatisfy({ $0 != nil }) else { return ZV_PDF_IO }
        return copies.map { UnsafePointer($0) }.withUnsafeBufferPointer { body($0.baseAddress) }
    }
}
