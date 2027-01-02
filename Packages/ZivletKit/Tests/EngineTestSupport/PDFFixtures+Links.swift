import Foundation

/// Two-page PDFs whose links go to places by name, for a merge.
extension PDFFixtures {
    /// A link on page 1 of `linked`, and what it says.
    public enum NamedLink: Int, CaseIterable, Sendable {
        /// Names that the first file of a merge has too, for its own page 1: a text, and a name proper.
        case sharedText, sharedName
        /// Names of this file only, one in each of the two places a PDF keeps them in; one leads to an entry of its own.
        case ownText, ownName, ownEntry
        /// In an action, and in the action after one.
        case action, nextAction
        /// A text that only the older place has, where lenient viewers look too.
        case textInTheOldPlace
        /// A page by its number.
        case pageNumber
        /// A name that only the first file has, and one that neither has.
        case othersOnly, nowhere

        /// Whether it leads to page 2 of its own file.
        public var leads: Bool { self != .othersOnly && self != .nowhere }

        fileprivate var entry: String {
            let goTo = "/S /GoTo /D"
            return switch self {
            case .sharedText: "/Dest (both)"
            case .sharedName: "/Dest /both"
            case .ownText: "/Dest (own)"
            case .ownName: "/Dest /own"
            case .ownEntry: "/Dest (entry)"
            case .action: "/A << \(goTo) (both) >>"
            case .nextAction: "/A << /S /Named /N /Print /Next [<< \(goTo) /both >>] >>"
            case .textInTheOldPlace: "/A << \(goTo) (old) >>"
            case .pageNumber: "/Dest [1 /Fit]"
            case .othersOnly: "/Dest (first)"
            case .nowhere: "/A << \(goTo) (nowhere) >>"
            }
        }
    }

    /// Two pages; page 1 has a link for each `NamedLink`, and the names lead to page 2, as does the bookmark.
    public static func linked(in dir: URL, name: String = "linked.pdf") throws -> URL {
        let links = NamedLink.allCases.map {
            "<< /Type /Annot /Subtype /Link /Rect [0 \($0.rawValue) 9 9] \($0.entry) >>"
        }
        let texts = "(both) [4 0 R /Fit] (entry) << /D [4 0 R /Fit] >> (own) [4 0 R /Fit]"
        return try named(
            texts: texts, names: "/both [4 0 R /Fit] /own << /D 7 0 R >> /old [4 0 R /Fit]",
            annotations: links.joined(separator: " "), bookmark: "(both)", in: dir, name: name)
    }

    /// Two pages with names that lead to page 1, and a link and a bookmark that use one.
    public static func named(in dir: URL, name: String = "named.pdf") throws -> URL {
        try named(
            texts: "(both) [3 0 R /Fit] (first) [3 0 R /Fit]", names: "/both [3 0 R /Fit] /first [3 0 R /Fit]",
            annotations: "<< /Type /Annot /Subtype /Link /Rect [0 0 9 9] /Dest (both) >>", bookmark: "(both)", in: dir,
            name: name)
    }

    private static func named(
        texts: String, names: String, annotations: String, bookmark: String, in dir: URL, name: String
    ) throws -> URL {
        try raw(
            in: dir, name: name,
            objects: [
                "<< /Type /Catalog /Pages 2 0 R /Outlines 5 0 R /Names << /Dests << /Names [\(texts)] >> >> "
                    + "/Dests << \(names) >> >>",
                "<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 /MediaBox [0 0 100 100] >>",
                "<< /Type /Page /Parent 2 0 R /Annots [\(annotations)] >>", "<< /Type /Page /Parent 2 0 R >>",
                "<< /Type /Outlines /First 6 0 R /Last 6 0 R /Count 1 >>",
                "<< /Title (Mark) /Parent 5 0 R /Dest \(bookmark) >>", "[4 0 R /Fit]",
            ])
    }

    /// Two pages labelled "`prefix`3" and "`prefix`4", with each part of the label an object of its own.
    public static func labelledApart(_ prefix: String, in dir: URL, name: String) throws -> URL {
        try raw(
            in: dir, name: name,
            objects: [
                "<< /Type /Catalog /Pages 2 0 R /PageLabels << /Nums [0 << /S 5 0 R /P 6 0 R /St 7 0 R >>] >> >>",
                "<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 /MediaBox [0 0 612 792] >>",
                "<< /Type /Page /Parent 2 0 R >>", "<< /Type /Page /Parent 2 0 R >>", "/D", "(\(prefix))", "3",
            ])
    }
}
