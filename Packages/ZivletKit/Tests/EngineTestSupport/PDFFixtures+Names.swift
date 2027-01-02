import Foundation

/// Two-page PDFs in which one name stands for several resources, or stands where it names none.
extension PDFFixtures {
    /// A kind of resource, and the operator that uses one.
    public enum ResourceKind: String, CaseIterable, Sendable {
        case picture = "XObject"
        case font = "Font"
        case pattern = "Pattern"
        case state = "ExtGState"
        case shading = "Shading"
        case colourSpace = "ColorSpace"
        case properties = "Properties"

        /// Content that uses /R7 as this kind.
        fileprivate var use: String {
            let square = "0 0 50 50 re f"
            return switch self {
            case .picture: "/R7 Do"
            case .font: "BT /R7 30 Tf 10 50 Td (Zi) Tj ET"
            case .pattern: "/Pattern cs /R7 scn \(square)"
            case .state: "/R7 gs \(square)"
            case .shading: "/R7 sh"
            case .colourSpace: "/R7 cs 1 0 0 scn \(square)"
            case .properties: "/Span /R7 BDC \(square) EMC"
            }
        }

        /// An object of this kind that holds `mark`.
        fileprivate func object(_ mark: String) -> String {
            switch self {
            case .picture: stream("\(form) /Mark (\(mark))", "1 0 0 rg 0 0 40 40 re f")
            case .font: "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Mark (\(mark)) >>"
            case .pattern:
                stream(
                    "/Type /Pattern /PatternType 1 /PaintType 1 /TilingType 1 /BBox [0 0 9 9] /XStep 9 /YStep 9 "
                        + "/Resources << >> /Mark (\(mark))", "0 0 1 rg 0 0 5 5 re f")
            case .state: "<< /Type /ExtGState /ca 0.5 /Mark (\(mark)) >>"
            case .shading:
                "<< /ShadingType 2 /ColorSpace /DeviceRGB /Coords [0 0 100 100] /Mark (\(mark)) "
                    + "/Function << /FunctionType 2 /Domain [0 1] /C0 [1 0 0] /C1 [0 0 1] /N 1 >> >>"
            case .colourSpace: "[/CalRGB << /WhitePoint [0.95 1 1.09] /Mark (\(mark)) >>]"
            case .properties: "<< /Mark (\(mark)) >>"
            }
        }
    }

    private static let form = "/Type /XObject /Subtype /Form /BBox [0 0 90 90]"

    /// Both pages use /R7 from one shared dictionary, page 1 as one kind of resource and page 2 as another.
    public static func oneName(
        _ first: ResourceKind, _ second: ResourceKind, in dir: URL, name: String = "X.pdf"
    ) throws -> URL {
        let shared = "<< /\(first.rawValue) << /R7 7 0 R >> /\(second.rawValue) << /R7 8 0 R >> >>"
        return try twoPages(
            shared, contents: [first.use, second.use],
            resources: [first.object(mark(page: 1)), second.object(mark(page: 2))], in: dir, name: name)
    }

    /// Page 1 draws /Im1 and mentions /Im2, page 2's picture, in a place where it names nothing.
    public enum Mention: String, CaseIterable, Sendable {
        case text, hexText, comment, tag, nestedEntry, intent, pictureData, pictureFilter

        fileprivate var content: String {
            switch self {
            case .text: "BT (/Im2 Do \\( /Im2 Do) Tj ET /Im1 Do"
            case .hexText: "BT <2F496D3220446F> Tj ET /Im1 Do"
            case .comment: "% /Im2 Do\n/Im1 Do"
            case .tag: "/Im2 BMC /Im1 Do EMC"
            case .nestedEntry: "/Span << /Im2 [/Im2 << /E /Im2 >>] >> BDC /Im1 Do EMC"
            case .intent: "/Im2 ri /Im1 Do"
            case .pictureData: "q 9 0 0 9 50 50 cm BI /W 3 /H 1 /BPC 8 /CS /RGB ID /Im2 Do( EI Q /Im1 Do"
            case .pictureFilter: "q 9 0 0 9 50 50 cm BI /W 1 /H 1 /BPC 8 /CS /G /Intent /Im2 ID a EI Q /Im1 Do"
            }
        }
    }

    public static func mentioning(_ mention: Mention, in dir: URL, name: String = "X.pdf") throws -> URL {
        try pictures(first: mention.content, in: dir, name: name)
    }

    /// Page 1 draws /Im1 and has /Im2 where nobody can tell what, if anything, it names.
    public enum Doubt: String, CaseIterable, Sendable {
        /// An operator there is none of, and a use with something left over before it.
        case unknownOperator, leftOver, atTheEnd, inAList
        /// Something that is not PDF, which readers leave in different ways: a bracket, a picture with two ends, one
        /// with none, and a text with no end.
        case afterABadToken, pictureWithTwoEnds, pictureWithAnEndInIt, strayPictureData, openDictionary

        fileprivate var content: String {
            switch self {
            case .unknownOperator: "/Im1 Do /Im2 Zz"
            case .leftOver: "/Im2 /Im1 Do"
            case .atTheEnd: "/Im1 Do /Im2"
            case .inAList: "[/Im2] 0 d /Im1 Do"
            case .afterABadToken: "/Im1 Do ) (/Im2 Do) Tj"
            case .pictureWithTwoEnds:
                "/Im1 Do q 9 0 0 9 50 50 cm BI /W 1 /H 1 /BPC 8 /CS /G ID a EI ) /Im2 Do EI Q"
            case .pictureWithAnEndInIt:
                "/Im1 Do q 9 0 0 9 50 50 cm BI /W 1 /H 1 /BPC 8 /CS /G ID aEI ) /Im2 Do EI Q"
            case .strayPictureData: "/Im1 Do ID /Im2 Do EI"
            case .openDictionary: "/Im1 Do << /Im2 Do"
            }
        }
    }

    public static func doubting(_ doubt: Doubt, in dir: URL, name: String = "X.pdf") throws -> URL {
        try pictures(first: doubt.content, in: dir, name: name)
    }

    /// Page 1 has a picture in its content with its colours from the shared dictionary.
    public static func inlinePicture(in dir: URL, name: String = "X.pdf") throws -> URL {
        let picture = "q 50 0 0 50 0 0 cm BI /W 1 /H 1 /BPC 8 /CS /R7 ID abc EI Q"
        let space = { (mark: String) in "[/CalRGB << /WhitePoint [0.95 1 1.09] /Gamma [4 4 4] /Mark (\(mark)) >>]" }
        return try twoPages(
            "<< /ColorSpace << /R7 7 0 R /R8 8 0 R >> >>",
            contents: [picture, picture.replacing("/R7", with: "/R8")],
            resources: [space(mark(page: 1)), space(mark(page: 2))], in: dir, name: name)
    }

    /// Page 1's content is in two streams, cut between a name and the operator that uses it.
    public static func cutContent(in dir: URL, name: String = "X.pdf") throws -> URL {
        try pictures(first: "/Im1", rest: "Do", in: dir, name: name)
    }

    /// What makes page 1's content, which mentions /Im2 in a text and draws /Im1, a lot to read.
    public enum Bulk: CaseIterable, Sendable {
        /// Spaces, up to just under the most that is read in memory, and past it.
        case underTheLimit, overTheLimit
        /// Operands with no operator, and more names than any page has.
        case operands, names

        fileprivate var content: String {
            let (own, most) = ("(/Im2) Tj /Im1 Do ", 64 << 20)
            return switch self {
            case .underTheLimit: own + String(repeating: " ", count: most - 1_000)
            case .overTheLimit: own + String(repeating: " ", count: most)
            case .operands: "/Im2 " + String(repeating: "/a ", count: 3_000_000) + "/Im1 Do"
            case .names: own + (0..<200_000).map { "/N\($0) gs" }.joined(separator: " ")
            }
        }
    }

    public static func bulky(_ bulk: Bulk, in dir: URL, name: String = "X.pdf") throws -> URL {
        try pictures(first: bulk.content, in: dir, name: name)
    }

    /// Page 1 draws the first of `count` forms, which each draw the next one and name something nobody has. The last
    /// one draws /Im1, and /Im2 is page 2's; all share one dictionary.
    public static func nested(_ count: Int, in dir: URL, name: String = "X.pdf") throws -> URL {
        let names = (0..<count).map { "/F\($0) \(10 + $0) 0 R" }.joined(separator: " ")
        let page = "/Type /Page /Parent 2 0 R /Resources 3 0 R"
        let forms = (0..<count).map { index in
            stream("\(form) /Resources 3 0 R", "/Absent\(index) gs /\(index + 1 < count ? "F\(index + 1)" : "Im1") Do")
        }
        return try raw(
            in: dir, name: name,
            objects: [
                "<< /Type /Catalog /Pages 2 0 R >>",
                "<< /Type /Pages /Kids [4 0 R 5 0 R] /Count 2 /MediaBox [0 0 100 100] >>",
                "<< /XObject << /Im1 6 0 R /Im2 7 0 R \(names) >> >>",
                "<< \(page) /Contents 8 0 R >>", "<< \(page) /Contents 9 0 R >>",
                stream("\(form) /Mark (\(mark(page: 1)))", "1 0 0 rg 0 0 40 40 re f"),
                stream("\(form) /Mark (\(mark(page: 2)))", "0 1 0 rg 40 40 40 40 re f"),
                stream("", "/F0 Do"), stream("", "/Im2 Do"),
            ] + forms)
    }

    private static func pictures(first: String, rest: String = "", in dir: URL, name: String) throws -> URL {
        try twoPages(
            "<< /XObject << /Im1 7 0 R /Im2 8 0 R >> >>", contents: [first, "/Im2 Do"], rest: rest,
            resources: [
                stream("\(form) /Mark (\(mark(page: 1)))", "1 0 0 rg 0 0 40 40 re f"),
                stream("\(form) /Mark (\(mark(page: 2)))", "0 1 0 rg 40 40 40 40 re f"),
            ], in: dir, name: name)
    }

    /// Ids: pages 3-4, contents 5-6, resources 7-8, the rest of page 1's content 9, the shared dictionary 10.
    private static func twoPages(
        _ shared: String, contents: [String], rest: String = "", resources: [String], in dir: URL, name: String
    ) throws -> URL {
        let page = "/Type /Page /Parent 2 0 R /Resources 10 0 R"
        return try raw(
            in: dir, name: name,
            objects: [
                "<< /Type /Catalog /Pages 2 0 R >>",
                "<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 /MediaBox [0 0 100 100] >>",
                "<< \(page) /Contents [5 0 R 9 0 R] >>", "<< \(page) /Contents 6 0 R >>",
                stream("", contents[0]), stream("", contents[1]),
            ] + resources + [stream("", rest), shared])
    }
}
