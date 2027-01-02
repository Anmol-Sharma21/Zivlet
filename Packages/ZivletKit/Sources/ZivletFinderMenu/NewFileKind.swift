/// A kind of file New File offers. Kinds whose apps refuse an empty file start from a blank template.
public enum NewFileKind: String, CaseIterable, Sendable {
    case text, markdown, richText, word, excel, powerPoint, pages, numbers, csv, json, html

    public var title: String {
        switch self {
        case .text: "Text File"
        case .markdown: "Markdown File"
        case .richText: "Rich Text Document"
        case .word: "Word Document"
        case .excel: "Excel Spreadsheet"
        case .powerPoint: "PowerPoint Presentation"
        case .pages: "Pages Document"
        case .numbers: "Numbers Spreadsheet"
        case .csv: "CSV File"
        case .json: "JSON File"
        case .html: "HTML File"
        }
    }

    public var fileExtension: String {
        switch self {
        case .text: "txt"
        case .markdown: "md"
        case .richText: "rtf"
        case .word: "docx"
        case .excel: "xlsx"
        case .powerPoint: "pptx"
        case .pages: "pages"
        case .numbers: "numbers"
        case .csv: "csv"
        case .json: "json"
        case .html: "html"
        }
    }

    /// The blank document in the extension's Resources, for formats that are ZIP packages.
    public var templateName: String? {
        switch self {
        case .word, .excel, .powerPoint, .pages, .numbers: "Blank.\(fileExtension)"
        case .text, .markdown, .richText, .csv, .json, .html: nil
        }
    }

    /// What a new file holds when it has no template: empty unless the format needs something to open.
    var contents: String {
        switch self {
        case .richText: "{\\rtf1\\ansi\\deff0{\\fonttbl{\\f0 Helvetica;}}\\f0\\fs24 }\n"
        case .json: "{}\n"
        case .html:
            "<!DOCTYPE html>\n<html>\n<head><meta charset=\"utf-8\"><title></title></head>\n<body></body>\n</html>\n"
        default: ""
        }
    }

    init?(fileExtension: String) {
        let lowered = fileExtension.lowercased()
        guard let kind = Self.allCases.first(where: { $0.fileExtension == lowered }) else { return nil }
        self = kind
    }
}
