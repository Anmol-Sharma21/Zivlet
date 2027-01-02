import Foundation
import TestSupport

/// Packages shaped like Word, Excel and PowerPoint files, made at test time from text written for Zivlet. They were
/// never opened in Office: the engine treats a package as bytes.
public enum OOXMLFixtures: String, CaseIterable, Sendable {
    case docx, docm, xlsx, xlsb, pptx

    /// How large the package is: a random stored part makes up the size.
    public enum Size: Sendable {
        /// Below 4,096 bytes, so the encrypted package lies in the mini stream.
        case tiny
        /// About 160 KB.
        case small
        /// About 7 MB: over the version 3 limit.
        case wide
        /// 38 MB, the size the time budget names.
        case large

        var randomBytes: Int {
            switch self {
            case .tiny: 0
            case .small: 160_000
            case .wide: 7_000_000
            case .large: 38_000_000
            }
        }
    }

    public func package(_ size: Size = .tiny, seed: UInt64 = 1) -> Data {
        let blob = size.randomBytes == 0 ? [] : [("customXml/blob.bin", SeededBytes.data(size.randomBytes, seed: seed))]
        return StoredZip.archive(
            [("[Content_Types].xml", xml(contentTypes)), ("_rels/.rels", xml(relations))] + parts + blob)
    }

    private static let line = "Lock this file before you send it. भेजने से पहले इस फ़ाइल को लॉक करें।"
    private static let main = "application/vnd.openxmlformats-officedocument."

    /// The main part's path and content type.
    private var mainPart: (path: String, type: String) {
        switch self {
        case .docx: ("word/document.xml", Self.main + "wordprocessingml.document.main+xml")
        case .docm: ("word/document.xml", "application/vnd.ms-word.document.macroEnabled.main+xml")
        case .xlsx: ("xl/workbook.xml", Self.main + "spreadsheetml.sheet.main+xml")
        case .xlsb: ("xl/workbook.bin", "application/vnd.ms-excel.sheet.binary.macroEnabled.main")
        case .pptx: ("ppt/presentation.xml", Self.main + "presentationml.presentation.main+xml")
        }
    }

    private func xml(_ body: String) -> Data {
        Data((#"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>"# + "\n" + body).utf8)
    }

    private var contentTypes: String {
        #"<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">"#
            + #"<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>"#
            + #"<Default Extension="bin" ContentType="application/octet-stream"/>"#
            + #"<Override PartName="/\#(mainPart.path)" ContentType="\#(mainPart.type)"/></Types>"#
    }

    private var relations: String {
        #"<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" "#
            + #"Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" "#
            + #"Target="\#(mainPart.path)"/></Relationships>"#
    }

    private var parts: [(String, Data)] {
        let schema = "http://schemas.openxmlformats.org/"
        switch self {
        case .docx, .docm:
            let body = "<w:body><w:p><w:r><w:t>\(Self.line)</w:t></w:r></w:p></w:body>"
            return [
                (
                    mainPart.path,
                    xml(#"<w:document xmlns:w="\#(schema)wordprocessingml/2006/main">\#(body)</w:document>"#)
                )
            ]
        case .xlsx:
            let cell = #"<c r="A1" t="inlineStr"><is><t>\#(Self.line)</t></is></c>"#
            let sheet = #"<sheetData><row r="1">\#(cell)</row></sheetData>"#
            let space = #"xmlns="\#(schema)spreadsheetml/2006/main""#
            return [
                (mainPart.path, xml(#"<workbook \#(space)><sheets/></workbook>"#)),
                ("xl/worksheets/sheet1.xml", xml(#"<worksheet \#(space)>\#(sheet)</worksheet>"#)),
            ]
        case .xlsb: return [(mainPart.path, SeededBytes.data(700, seed: 7))]
        case .pptx:
            let space = #"xmlns:p="\#(schema)presentationml/2006/main""#
            return [
                (mainPart.path, xml(#"<p:presentation \#(space)/>"#)),
                ("docProps/note.xml", xml("<note>\(Self.line)</note>")),
            ]
        }
    }
}

/// Bytes that look random and come out the same for the same seed.
public enum SeededBytes {
    public static func data(_ count: Int, seed: UInt64) -> Data {
        var random = SplitMix64(seed: seed)
        let words = (0..<(count / 8 + 1)).map { _ in random.next() }
        return words.withUnsafeBytes { Data($0.prefix(count)) }
    }
}
