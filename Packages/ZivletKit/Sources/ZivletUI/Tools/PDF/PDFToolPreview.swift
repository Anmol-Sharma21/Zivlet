import Foundation
import SwiftUI
import ZivletCore
import ZivletRuntime

#if DEBUG
    /// The states of the Compress, Split and Merge windows for screenshots, with made-up
    /// files: names only, nothing is read and Apply starts nothing.
    public enum PDFToolPreview: String, CaseIterable, Sendable {
        case compressPlain, compressFields, compressLocked
        case splitEveryPage, splitEveryN, splitRanges, splitRangeError, splitOddEven
        case mergeLocked

        private static let pages = 63

        public func content() -> any WindowToolContent {
            switch self {
            case .compressPlain: compress(.read(pages: Self.pages, hasFields: false, isSigned: false))
            case .compressFields: compress(.read(pages: 2, hasFields: true, isSigned: false))
            case .compressLocked: compress(.locked)
            case .splitEveryPage: split { $0.choosing(.everyPage) }
            case .splitEveryN: split { $0.choosing(.everyN).stepping(to: 4) }
            case .splitRanges: split { $0.choosing(.ranges).typing("1-3, 7, 10-end") }
            case .splitRangeError: split { $0.choosing(.ranges).typing("1-3, 70") }
            case .splitOddEven: split { $0.choosing(.oddEven) }
            case .mergeLocked: merge()
            }
        }

        private static func files(_ names: [String]) -> [URL] {
            names.map { URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: $0) }
        }

        private func compress(_ facts: PDFFileFacts) -> any WindowToolContent {
            let model = CompressPDFModel(
                files: Self.files(["Budget 2026.pdf"]), remembered: .defaults,
                decimalSeparator: Locale.current.decimalSeparator ?? ".")
            return Self.content(model, [facts]) { AnyView(CompressPDFView(state: $0)) }
        }

        private func split(_ choose: (SplitPDFModel) -> SplitPDFModel) -> any WindowToolContent {
            let facts = [PDFFileFacts.read(pages: Self.pages, hasFields: false, isSigned: false)]
            let model = SplitPDFModel(files: Self.files(["Handbook.pdf"]), remembered: .defaults)
            return Self.content(choose(model.with(facts: facts)), facts) { AnyView(SplitPDFView(state: $0)) }
        }

        private func merge() -> any WindowToolContent {
            let model = MergePDFModel(files: Self.files(["Cover.pdf", "Budget 2026.pdf", "Handbook.pdf"]))
            let facts = [
                PDFFileFacts.read(pages: 1, hasFields: false, isSigned: false), .locked,
                .read(pages: Self.pages, hasFields: false, isSigned: false),
            ]
            return Self.content(model, facts) { AnyView(MergePDFView(state: $0)) }
        }

        /// The facts are there from the start, so the window never shows as still reading.
        private static func content<Model: PDFToolModel>(
            _ model: Model, _ facts: [PDFFileFacts], view: (PDFToolState<Model>) -> AnyView
        ) -> any WindowToolContent {
            PDFToolContent(
                model.with(facts: facts), facts: { _ in facts }, view: view, remember: { _ in }, submit: { _ in })
        }
    }
#endif
