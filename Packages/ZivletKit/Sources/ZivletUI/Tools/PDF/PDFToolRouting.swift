import Foundation
import ZivletCore

/// Where a drop on a tool goes when it may be one of the PDF tools. Pure: the formats and ⌥ decide.
nonisolated public enum PDFToolRouting {
    public enum Window: Sendable, Hashable { case compress, split, merge }

    public enum Route: Sendable, Hashable {
        /// SPLIT without ⌥ runs at once, one file per page.
        case splitEveryPage
        case window(Window)
        /// Another tool, or files that are not all PDFs.
        case notMine
    }

    public static func route(tool: ToolID, formats: [FormatID?], optionHeld: Bool) -> Route {
        guard !formats.isEmpty, formats.allSatisfy({ $0 == .pdf }) else { return .notMine }
        switch tool {
        case .shrink: return .window(.compress)
        case .pdfSplit: return optionHeld ? .window(.split) : .splitEveryPage
        case .pdfCombine: return formats.count > 1 ? .window(.merge) : .notMine
        default: return .notMine
        }
    }

    /// What each file's name says it is.
    public static func formats(_ files: [URL]) -> [FormatID?] {
        files.map { FormatRegistry.standard.formatID(fileName: $0.lastPathComponent) }
    }
}
