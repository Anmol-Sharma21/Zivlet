import Foundation

/// Two-page PDFs whose pages reach each other's objects, for Split: everything that belongs to one page alone holds
/// that page's mark, in a stream's dictionary or in a string, so a part that holds the other mark holds too much.
extension PDFFixtures {
    /// The mark of everything that only page 1 or only page 2 shows.
    public static func mark(page: Int) -> String { "ONLY-ON-PAGE-\(page)" }

    /// Where the two pages' pictures are.
    public enum SharedResources: String, CaseIterable, Sendable {
        /// Both pages name one /Resources dictionary with both pictures in it.
        case shared
        /// The page tree's root holds it, and the pages say nothing.
        case inherited
        /// Each page draws a form XObject that names the shared dictionary too.
        case throughForm
        /// Each page draws a form XObject without /Resources: its picture comes from the page's dictionary.
        case formWithoutResources
        /// The form's own dictionary lacks the picture it draws, and the page's has it.
        case formMissingName
        /// A tiling pattern paints the picture.
        case pattern
        /// A soft mask in a graphics state draws it.
        case softMask
        /// A Type 3 font's glyph draws it.
        case glyph
        /// An annotation's appearance names the shared dictionary.
        case appearance
        /// The page's content holds something that is not PDF before it draws the picture.
        case badToken
        /// The content spells the picture's name with a hexadecimal escape.
        case escapedName
    }

    /// Two pages, each with a different picture from one place.
    public static func sharing(_ resources: SharedResources, in dir: URL, name: String = "X.pdf") throws -> URL {
        let parts = (1...2).map { SharedPage(number: $0, resources: resources) }
        let root = resources == .inherited ? "/Resources 3 0 R" : ""
        let objects =
            [
                "<< /Type /Catalog /Pages 2 0 R >>",
                "<< /Type /Pages /Kids [4 0 R 5 0 R] /Count 2 /MediaBox [0 0 100 100] \(root) >>",
                "<< "
                    + ["XObject", "Pattern", "ExtGState", "Font"].map { kind in
                        "/\(kind) << \(parts.map { $0.entry(kind) }.joined(separator: " ")) >>"
                    }.joined(separator: " ") + " >>",
            ] + parts.map(\.page) + parts.map(\.content) + parts.map(\.picture) + parts.map(\.holder)
            + parts.map(\.font)
            + parts.map { "<< /Type /ExtGState /SMask << /S /Luminosity /G \($0.holderID) 0 R >> >>" }
            + parts.map(\.glyph)
        return try raw(in: dir, name: name, objects: objects)
    }

    /// What page 1 holds that leads to page 2's objects.
    public enum LeadToOtherPage: String, CaseIterable, Sendable {
        case linkDestination, nextAction, popup, reply, annotationPage, bead, hideAction, resetAction
        case fieldTree, looseFieldTree, signedCatalog, structureDestination, structureLink, privateData
        case threadAction, defaultResources, defaultFonts
    }

    /// Two pages where something on page 1 leads to page 2.
    public static func leading(_ lead: LeadToOtherPage, in dir: URL, name: String = "X.pdf") throws -> URL {
        let (own, other) = (mark(page: 1), mark(page: 2))
        let defaults =
            switch lead {
            case .defaultResources: "/DR << /XObject << /X 10 0 R >> >>"
            case .defaultFonts:
                "/DR << /Font << /Helv << /Type /Font /Subtype /Type1 /BaseFont /Helvetica >> "
                    + "/Own << /Type /Font /Subtype /Type1 /BaseFont /Courier >> "
                    + "/Two << /Type /Font /Subtype /Type1 /BaseFont /\(other) >> >> >>"
            default: ""
            }
        let acroForm = "/AcroForm << /Fields [12 0 R] /DA (/Helv 0 Tf) \(defaults) >>"
        let hasForm = [.fieldTree, .resetAction, .signedCatalog, .defaultResources, .defaultFonts].contains(lead)
        let catalog = (hasForm ? acroForm : "") + " /Outlines 15 0 R /StructTreeRoot 16 0 R"
        return try raw(
            in: dir, name: name,
            objects: [
                "<< /Type /Catalog /Pages 2 0 R \(catalog) >>",
                "<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 /MediaBox [0 0 100 100] >>",
                "<< /Type /Page /Parent 2 0 R /Contents 5 0 R /Annots [7 0 R] /StructParents 0 \(pageEntry(lead)) >>",
                "<< /Type /Page /Parent 2 0 R /Contents 6 0 R /Annots [8 0 R 9 0 R] /StructParents 1 >>",
                stream("/Mark (\(own))", "0 0 50 50 re f"),
                stream("/Mark (\(other))", "50 50 50 50 re f"),
                firstAnnotation(lead),
                // 8: page 2's note; 9: page 2's widget, with its appearance (10).
                "<< /Type /Annot /Subtype /Text /Rect [0 0 9 9] /P 4 0 R /Contents (\(other)) >>",
                "<< /Type /Annot /Subtype /Widget /Rect [0 0 9 9] /P 4 0 R /Parent 12 0 R /T (two) /FT /Tx "
                    + "/V (\(other)) /AP << /N 10 0 R >> >>",
                stream("/Type /XObject /Subtype /Form /BBox [0 0 9 9] /Mark (\(other))", "0 0 9 9 re f"),
                // 11: page 2's popup; 12: the field both pages' widgets hang from; 13 and 14: an article's beads.
                "<< /Type /Annot /Subtype /Popup /Rect [0 0 9 9] /P 4 0 R /Parent 8 0 R /Contents (\(other)) >>",
                "<< /T (form) /Kids [7 0 R 9 0 R] >>",
                "<< /Type /Bead /T << /I << /Title (\(other)) >> /F 13 0 R >> /N 14 0 R /V 14 0 R /P 3 0 R "
                    + "/R [0 0 9 9] >>",
                "<< /Type /Bead /N 13 0 R /V 13 0 R /P 4 0 R /R [0 0 9 9] /Mark (\(other)) >>",
                "<< /Type /Outlines /First 17 0 R /Last 17 0 R /Count 1 >>",
                "<< /Type /StructTreeRoot /K [18 0 R 19 0 R] >>",
                "<< /Title (\(other)) /Parent 15 0 R /Dest [4 0 R /Fit] >>",
                "<< /S /P /P 16 0 R /Pg 3 0 R /K 0 >>",
                "<< /S /P /P 16 0 R /Pg 4 0 R /K 0 /ActualText (\(other)) >>",
                // 20: a thread that leaves its type out.
                "<< /I << /Title (\(other)) >> /F 13 0 R >>",
            ])
    }

    /// Two pages that each draw a black square, a red one in a layer that is switched off over it, and a grey one whose
    /// colour comes from a colour space that applies without being named. Page 2's layer has its mark for a name.
    public static func layered(in dir: URL, name: String = "X.pdf", list: LayerList = .groups) throws -> URL {
        // Each layer is in a group of its own, and the groups' names are the pages' too.
        let groups = (1...2).map { "[(GROUP-\(mark(page: $0))) \(7 + $0) 0 R]" }
        let order =
            switch list {
            case .groups: "/Order [(All) [(Empty) [(\(mark(page: 2)))]] \(groups.joined(separator: " "))]"
            case .holdsItself, .doubles, .deepFirst, .endless: "/Order 10 0 R"
            }
        let layers = "<< /OCGs [8 0 R 9 0 R] /D << /OFF [8 0 R 9 0 R] \(order) >> >>"
        let body = "0 0 50 50 re f /OC /L BDC 1 0 0 rg 0 0 50 50 re f EMC 0.5 g 50 50 50 50 re f"
        let grey = "/ColorSpace << /DefaultGray [/CalGray << /WhitePoint [0.95 1 1.09] /Gamma 4 >>] >>"
        func page(_ number: Int) -> String {
            "<< /Type /Page /Parent 2 0 R /Contents \(4 + number) 0 R "
                + "/Resources << /Properties << /L \(7 + number) 0 R >> \(grey) >> >>"
        }
        return try raw(
            in: dir, name: name,
            objects: [
                "<< /Type /Catalog /Pages 2 0 R /OCProperties \(layers) >>",
                "<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 /MediaBox [0 0 100 100] >>",
                page(1), page(2), stream("", body), stream("", body), "null",
                "<< /Type /OCG /Name (\(mark(page: 1))) >>", "<< /Type /OCG /Name (\(mark(page: 2))) >>",
            ] + list.objects)
    }

    /// The list of layers a viewer shows. One that is followed wherever it leads takes two steps for each step before.
    public enum LayerList: String, CaseIterable, Sendable {
        case groups, holdsItself, doubles
        /// Its layers are in a list that is there 21 levels down first, and then in the list itself.
        case deepFirst
        /// More items than are followed.
        case endless

        /// The objects from 10 on, the list first.
        fileprivate var objects: [String] {
            switch self {
            case .groups: []
            case .holdsItself: ["[8 0 R 9 0 R 10 0 R 10 0 R]"]
            case .deepFirst:
                [
                    "[\(String(repeating: "[", count: 20))11 0 R\(String(repeating: "]", count: 20)) 11 0 R]",
                    "[8 0 R 9 0 R]",
                ]
            case .endless: ["[\(String(repeating: "8 0 R ", count: 100_010))]"]
            case .doubles: (11...30).map { "[8 0 R \($0) 0 R \($0) 0 R]" } + ["[8 0 R]"]
            }
        }
    }

    /// A form whose first page has a text field and a comment with a popup, and hides the comment with a button.
    public static func commentedForm(in dir: URL, name: String = "X.pdf") throws -> URL {
        try raw(
            in: dir, name: name,
            objects: [
                "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [5 0 R] >> >>",
                "<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 /MediaBox [0 0 100 100] >>",
                "<< /Type /Page /Parent 2 0 R /Annots [5 0 R 6 0 R 7 0 R 8 0 R] >>",
                "<< /Type /Page /Parent 2 0 R >>",
                "<< /Type /Annot /Subtype /Widget /Rect [0 0 9 9] /T (name) /FT /Tx /V (Zivlet) /P 3 0 R >>",
                "<< /Type /Annot /Subtype /Text /Rect [20 0 29 9] /Contents (note) /Popup 7 0 R /P 3 0 R >>",
                "<< /Type /Annot /Subtype /Popup /Rect [30 0 60 30] /Parent 6 0 R /P 3 0 R >>",
                "<< /Type /Annot /Subtype /Link /Rect [0 20 9 29] /A << /S /Hide /T 6 0 R >> /P 3 0 R >>",
            ])
    }

    private static func pageEntry(_ lead: LeadToOtherPage) -> String {
        switch lead {
        case .bead: "/B [13 0 R]"
        case .privateData: "/PieceInfo << /App << /Private << /Whole (\(mark(page: 2))) >> >> >>"
        default: ""
        }
    }

    /// Object 7, page 1's only annotation.
    private static func firstAnnotation(_ lead: LeadToOtherPage) -> String {
        let link = "/Subtype /Link"
        let entries =
            switch lead {
            case .linkDestination: "\(link) /Dest [4 0 R /Fit]"
            case .nextAction: "\(link) /A << /S /GoTo /D (x) /Next [<< /S /GoTo /D [4 0 R /Fit] >>] >>"
            case .popup: "/Subtype /Text /Popup 11 0 R"
            case .reply: "/Subtype /Text /IRT 8 0 R"
            case .annotationPage: "/Subtype /Text /P 4 0 R"
            case .hideAction: "\(link) /A << /S /Hide /T [8 0 R (form.two)] >>"
            case .resetAction: "\(link) /A << /S /ResetForm /Fields [12 0 R 9 0 R] >>"
            case .structureDestination: "\(link) /A << /S /GoTo /D [3 0 R /Fit] /SD [18 0 R /Fit] >>"
            case .structureLink: "\(link) /Dest [19 0 R /Fit]"
            case .threadAction: "\(link) /A << /S /Thread /D 20 0 R /B 14 0 R >>"
            case .fieldTree, .looseFieldTree, .defaultResources, .defaultFonts:
                "/Subtype /Widget /Parent 12 0 R /T (one) /FT /Tx /V (own) /DA (/Own 9 Tf)"
            case .signedCatalog:
                "/Subtype /Widget /Parent 12 0 R /T (one) /FT /Sig /V << /Type /Sig /Filter /Adobe.PPKLite "
                    + "/Reference [<< /Type /SigRef /TransformMethod /DocMDP /Data 1 0 R >>] >>"
            case .bead, .privateData: link
            }
        return "<< /Type /Annot /Rect [0 0 20 20] /Mark (\(mark(page: 1))) \(entries) >>"
    }

    static func stream(_ entries: String, _ body: String) -> String {
        "<< /Length \(body.utf8.count) \(entries) >>\nstream\n\(body)\nendstream"
    }
}

/// One page of `PDFFixtures.sharing` and the objects only it uses. Ids: pages 4-5, contents 6-7, pictures 8-9, the
/// form, pattern or glyph that draws the picture 10-11, fonts 12-13, graphics states 14-15, glyphs 16-17.
private struct SharedPage {
    let number: Int
    let resources: PDFFixtures.SharedResources

    private func id(_ first: Int) -> Int { first + number - 1 }
    var holderID: Int { id(10) }
    private var mark: String { "/Mark (\(PDFFixtures.mark(page: number)))" }

    func entry(_ kind: String) -> String {
        switch kind {
        case "XObject":
            // A form that misses the name must not find it in its own dictionary, which is object 3 elsewhere.
            "/Im\(number) \(id(8)) 0 R /Fm\(number) \(holderID) 0 R"
        case "Pattern": "/P\(number) \(holderID) 0 R"
        case "ExtGState": "/GS\(number) \(id(14)) 0 R"
        default: "/T\(number) \(id(12)) 0 R"
        }
    }

    var page: String {
        let own = resources == .inherited ? "" : "/Resources 3 0 R"
        let annotation =
            resources == .appearance
            ? "/Annots [<< /Type /Annot /Subtype /Stamp /Rect [0 0 90 90] /F 4 /AP << /N \(holderID) 0 R >> >>]" : ""
        return "<< /Type /Page /Parent 2 0 R /Contents \(id(6)) 0 R \(own) \(annotation) >>"
    }

    var content: String {
        let picture = "90 0 0 90 0 0 cm"
        let body =
            switch resources {
            case .shared, .inherited: "q \(picture) /Im\(number) Do Q"
            case .throughForm, .formWithoutResources: "q /Fm\(number) Do Q"
            case .formMissingName: "0 0 5 5 re f q /Fm\(number) Do Q"
            case .pattern: "/Pattern cs /P\(number) scn 0 0 90 90 re f"
            case .softMask: "q /GS\(number) gs 0 0 1 rg 0 0 90 90 re f Q"
            case .glyph: "BT /T\(number) 90 Tf (a) Tj ET"
            case .appearance: "0 0 5 5 re f"
            case .badToken: "q ) >> \(picture) /Im\(number) Do Q"
            case .escapedName: "q \(picture) /I#6D\(number) Do Q"
            }
        return PDFFixtures.stream(mark, body)
    }

    /// Two by one pixels, other colours on each page.
    var picture: String {
        let pixels = number == 1 ? "FF0000FFFF00>" : "00FF000000FF>"
        return PDFFixtures.stream(
            "/Type /XObject /Subtype /Image /Width 2 /Height 1 /BitsPerComponent 8 /ColorSpace /DeviceRGB "
                + "/Filter /ASCIIHexDecode \(mark)", pixels)
    }

    var holder: String {
        let own =
            switch resources {
            case .formWithoutResources: ""
            case .formMissingName: "/Resources << /XObject << /Other \(id(8)) 0 R >> >>"
            default: "/Resources 3 0 R"
            }
        let kind =
            switch resources {
            case .pattern: "/Type /Pattern /PatternType 1 /PaintType 1 /TilingType 1 /XStep 90 /YStep 90"
            case .softMask: "/Type /XObject /Subtype /Form /Group << /S /Transparency /CS /DeviceRGB >>"
            default: "/Type /XObject /Subtype /Form"
            }
        return PDFFixtures.stream("\(kind) /BBox [0 0 90 90] \(own) \(mark)", "q 90 0 0 90 0 0 cm /Im\(number) Do Q")
    }

    var font: String {
        "<< /Type /Font /Subtype /Type3 /FontBBox [0 0 1 1] /FontMatrix [1 0 0 1 0 0] /FirstChar 97 /LastChar 97 "
            + "/Widths [1] /Encoding << /Type /Encoding /Differences [97 /a] >> /Resources 3 0 R "
            + "/CharProcs << /a \(glyphID) 0 R >> >>"
    }

    private var glyphID: Int { id(16) }

    var glyph: String { PDFFixtures.stream(mark, "1 0 d0 /Im\(number) Do") }
}

/// Something a lossy Compress could lose, all of it past page 1 or below the first level.
public enum LostContent: String, CaseIterable, Sendable {
    case secondPagesText, secondPagesLink, secondPagesNote, innerBookmark
    /// All but the second page's first word.
    case mostOfTheText
    /// The link is there and goes to its own page, or to another address.
    case linkTarget, linkAddress
}

extension PDFFixtures {
    /// Two pages of text, the second with a link and a note, and a bookmark inside another; without `lost`.
    public static func contents(in dir: URL, name: String = "X.pdf", without lost: LostContent? = nil) throws -> URL {
        let annotations =
            (lost == .secondPagesLink ? "" : "8 0 R ") + (lost == .secondPagesNote ? "" : "9 0 R ") + "13 0 R 14 0 R"
        let text = { (words: String) in stream("", "BT /F1 12 Tf 20 50 Td (\(words)) Tj ET") }
        let page = "/Type /Page /Parent 2 0 R /Resources << /Font << /F1 7 0 R >> >>"
        return try raw(
            in: dir, name: name,
            objects: [
                "<< /Type /Catalog /Pages 2 0 R /Outlines 10 0 R /Names << /Dests << /Names [(one) [3 0 R /Fit]] >> >> >>",
                "<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 /MediaBox [0 0 200 100] >>",
                "<< \(page) /Contents 5 0 R >>", "<< \(page) /Contents 6 0 R /Annots [\(annotations)] >>",
                text("First"),
                lost == .secondPagesText
                    ? stream("", "0 0 50 50 re f")
                    : text(lost == .mostOfTheText ? "Second" : "Second page with a line of text"),
                "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
                "<< /Type /Annot /Subtype /Link /Rect [0 0 50 50] /Dest [\(lost == .linkTarget ? 4 : 3) 0 R /Fit] >>",
                "<< /Type /Annot /Subtype /Text /Rect [60 60 80 80] /Contents (Note) >>",
                "<< /Type /Outlines /First 11 0 R /Last 11 0 R /Count 1 >>",
                "<< /Title (Outer) /Parent 10 0 R /Dest [3 0 R /Fit] "
                    + (lost == .innerBookmark ? ">>" : "/First 12 0 R /Last 12 0 R /Count 1 >>"),
                "<< /Title (Inner) /Parent 11 0 R /Dest [4 0 R /Fit] >>",
                "<< /Type /Annot /Subtype /Link /Rect [90 0 99 9] /A << /S /URI "
                    + "/URI (https://example.com/\(lost == .linkAddress ? "b" : "a")) >> >>",
                "<< /Type /Annot /Subtype /Link /Rect [90 20 99 29] /A << /S /GoTo /D (one) >> >>",
            ])
    }
}
