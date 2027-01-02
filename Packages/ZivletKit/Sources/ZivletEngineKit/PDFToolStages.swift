import Foundation
import ZivletCore

/// A merge: every page of `sources` in order, in one file without encryption. The counts are what
/// verify holds the output to. Like every plan it carries no password.
public struct PDFMergeStage: Sendable, Codable, Equatable {
    public let sources: [URL]
    public let pageCount: Int
    /// The fields of every page of every input (see `PDFPreflight.fieldsOnPages`); the output has exactly these.
    public let fieldsOnPages: Int
    public let signaturesOnPages: Int
    /// An input has a form with fields on its pages, not only loose widgets, so the output has a form too.
    public let hasForm: Bool
    /// The first input's bookmarks, the only ones kept.
    public let outlineCount: Int
    public let anyEncrypted: Bool

    public init(
        sources: [URL], pageCount: Int, fieldsOnPages: Int = 0, signaturesOnPages: Int = 0, hasForm: Bool = false,
        outlineCount: Int = 0, anyEncrypted: Bool
    ) {
        self.sources = sources
        self.pageCount = pageCount
        self.fieldsOnPages = fieldsOnPages
        self.signaturesOnPages = signaturesOnPages
        self.hasForm = hasForm
        self.outlineCount = outlineCount
        self.anyEncrypted = anyEncrypted
    }
}

/// A split: each part of `source` in a file of its own in the staged folder. `facts` is what pre-flight read
/// of the source; verify compares every part's encryption with it.
public struct PDFSplitStage: Sendable, Codable, Equatable {
    public struct Part: Sendable, Codable, Equatable {
        public let name: String
        /// Counted from 1, in the order they are written.
        public let pages: [Int]

        public init(name: String, pages: [Int]) {
            self.name = name
            self.pages = pages
        }
    }

    public let source: URL
    public let parts: [Part]
    public let facts: PDFPreflight

    public init(source: URL, parts: [Part], facts: PDFPreflight) {
        self.source = source
        self.parts = parts
        self.facts = facts
    }
}

/// A PDF's pages as pictures: one page is the staged file, several are items of the staged folder.
public struct PDFRenderStage: Sendable, Codable, Equatable {
    public struct Page: Sendable, Codable, Equatable {
        public let name: String
        /// In pixels, which verify holds the picture to.
        public let width: Int
        public let height: Int

        public init(name: String, width: Int, height: Int) {
            self.name = name
            self.width = width
            self.height = height
        }
    }

    public let source: URL
    public let target: FormatID
    public let pages: [Page]

    public init(source: URL, target: FormatID, pages: [Page]) {
        self.source = source
        self.target = target
        self.pages = pages
    }
}

/// A PDF's text as one file. `languages` are the identifiers a page without text is recognised in, the first
/// one first.
public struct PDFTextStage: Sendable, Codable, Equatable {
    public let source: URL
    public let target: FormatID
    public let pageCount: Int
    public let languages: [String]

    public init(source: URL, target: FormatID, pageCount: Int, languages: [String]) {
        self.source = source
        self.target = target
        self.pageCount = pageCount
        self.languages = languages
    }
}

/// A compression of `source`, which had `inputBytes` when it was planned: an output that is not
/// smaller is not kept. `facts` is what pre-flight read, for verify.
public struct PDFCompressStage: Sendable, Codable, Equatable {
    public let source: URL
    public let level: CompressLevel
    public let inputBytes: Int64
    public let facts: PDFPreflight

    public init(source: URL, level: CompressLevel, inputBytes: Int64, facts: PDFPreflight) {
        self.source = source
        self.level = level
        self.inputBytes = inputBytes
        self.facts = facts
    }
}
