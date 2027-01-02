import Foundation

/// Two-page PDFs whose first page is hard to take apart. Both pages name one dictionary with everything in it.
extension PDFFixtures {
    public enum HardDrawing: String, CaseIterable, Sendable {
        /// A form that draws its picture and then itself.
        case drawsItself
        /// Two forms that draw each other.
        case loop
        /// Seventy forms, each drawing the next, the last one the picture.
        case deep
        /// A Type 3 font, not an object of its own, whose glyph is set in that same font.
        case fontInItself

        fileprivate var forms: [String] {
            switch self {
            case .drawsItself: ["/Im1 Do /F1 Do"]
            case .loop: ["/F2 Do", "/Im1 Do /F1 Do"]
            case .deep: (1..<70).map { "/F\($0 + 1) Do" } + ["/Im1 Do"]
            case .fontInItself: ["BT /T1 50 Tf (a) Tj ET"]
            }
        }
    }

    /// Two pages that each draw a picture named /SD, with a font named /PieceInfo.
    public static func oddNames(in dir: URL, name: String = "X.pdf") throws -> URL {
        let form = "/Type /XObject /Subtype /Form /BBox [0 0 90 90]"
        let font = "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"
        let page = "/Type /Page /Parent 2 0 R /Contents 6 0 R"
        return try raw(
            in: dir, name: name,
            objects: [
                "<< /Type /Catalog /Pages 2 0 R >>",
                "<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 /MediaBox [0 0 100 100] >>",
                "<< \(page) /Resources << /XObject << /SD 5 0 R >> /Font << /PieceInfo \(font) >> >> >>",
                "<< \(page) /Resources << /XObject << /SD 7 0 R >> /Font << /PieceInfo \(font) >> >> >>",
                stream(form, "1 0 0 rg 0 0 40 40 re f"),
                stream("", "/SD Do BT /PieceInfo 30 Tf 10 50 Td (Zi) Tj ET"),
                stream(form, "0 1 0 rg 40 40 40 40 re f"),
            ])
    }

    /// Two pages of text in Type 3 fonts that share their one glyph, which draws what each font's own resources have
    /// under one name.
    public static func sharedGlyph(in dir: URL, name: String = "X.pdf") throws -> URL {
        let form = "/Type /XObject /Subtype /Form /BBox [0 0 90 90]"
        let font = { (picture: String) in
            "<< /Type /Font /Subtype /Type3 /FontBBox [0 0 1 1] /FontMatrix [1 0 0 1 0 0] /FirstChar 97 /LastChar 97 "
                + "/Widths [1] /Encoding << /Differences [97 /a] >> /CharProcs << /a 7 0 R >> "
                + "/Resources << /XObject << \(picture) >> >> >>"
        }
        let page = "/Type /Page /Parent 2 0 R /Contents 10 0 R"
        return try raw(
            in: dir, name: name,
            objects: [
                "<< /Type /Catalog /Pages 2 0 R >>",
                "<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 /MediaBox [0 0 100 100] >>",
                "<< \(page) /Resources << /Font << /T 8 0 R >> >> >>",
                "<< \(page) /Resources << /Font << /T 9 0 R >> >> >>",
                stream("\(form) /Mark (\(mark(page: 1)))", "1 0 0 rg 0 0 1 1 re f"),
                stream("\(form) /Mark (\(mark(page: 2)))", "0 1 0 rg 0 0 1 1 re f"),
                stream("", "1 0 d0 /Im Do"),
                font("/Im 5 0 R /Unused 6 0 R"), font("/Im 6 0 R /Unused 5 0 R"),
                stream("", "BT /T 90 Tf (a) Tj ET"),
            ])
    }

    /// What of page 1 has a filter nobody knows.
    public enum Unreadable: String, CaseIterable, Sendable { case content, form, appearance }

    /// Everything can be read, so a part can be told from the other page whatever draws what.
    public static func drawing(_ way: HardDrawing, in dir: URL, name: String = "X.pdf") throws -> URL {
        try hard(forms: way.forms, content: "8 0 R", draws: "/F1 Do", page: "", in: dir, name: name)
    }

    /// Page 1 draws a square and has something that cannot be decoded; page 2 is an ordinary page.
    public static func unreadable(_ what: Unreadable, in dir: URL, name: String = "X.pdf") throws -> URL {
        let annotation =
            "/Annots [<< /Type /Annot /Subtype /Stamp /Rect [0 0 90 90] /F 4 /AP << /N 10 0 R >> >>]"
        return try hard(
            forms: [], content: what == .content ? "[8 0 R 10 0 R]" : "8 0 R", draws: what == .form ? "/F1 Do" : "",
            page: what == .appearance ? annotation : "", in: dir, name: name)
    }

    /// Ids: dictionary 3, pages 4-5, pictures 6-7, contents 8-9, forms from 10 on.
    private static func hard(
        forms: [String], content: String, draws: String, page: String, in dir: URL, name: String
    ) throws -> URL {
        let form = "/Type /XObject /Subtype /Form /BBox [0 0 90 90] /Resources 3 0 R"
        let names = (0...forms.count).map { "/F\($0 + 1) \($0 + 10) 0 R" }.joined(separator: " ")
        let font =
            "<< /Type /Font /Subtype /Type3 /FontBBox [0 0 1 1] /FontMatrix [1 0 0 1 0 0] /FirstChar 97 /LastChar 97 "
            + "/Widths [1] /Encoding << /Differences [97 /a] >> /Resources 3 0 R /CharProcs << /a 11 0 R >> >>"
        let glyph = "1 0 d0 0 0 1 1 re f /Im1 Do BT /T1 1 Tf (a) Tj ET"
        let last = forms.isEmpty ? stream("\(form) /Filter /Unknown", "/Im1 Do") : stream("", glyph)
        let first = "\(forms.isEmpty ? "0 0 50 50 re f" : "") \(draws)"
        return try raw(
            in: dir, name: name,
            objects: [
                "<< /Type /Catalog /Pages 2 0 R >>",
                "<< /Type /Pages /Kids [4 0 R 5 0 R] /Count 2 /MediaBox [0 0 100 100] >>",
                "<< /XObject << /Im1 6 0 R /Im2 7 0 R \(names) >> /Font << /T1 \(forms.count == 1 ? font : "null") >> >>",
                "<< /Type /Page /Parent 2 0 R /Resources 3 0 R /Contents \(content) \(page) >>",
                "<< /Type /Page /Parent 2 0 R /Resources 3 0 R /Contents 9 0 R >>",
                stream("\(form) /Mark (\(mark(page: 1)))", "1 0 0 rg 0 0 40 40 re f"),
                stream("\(form) /Mark (\(mark(page: 2)))", "0 1 0 rg 40 40 40 40 re f"),
                stream("", first), stream("", "/Im2 Do"),
            ] + forms.map { stream(form, $0) } + [last])
    }
}
