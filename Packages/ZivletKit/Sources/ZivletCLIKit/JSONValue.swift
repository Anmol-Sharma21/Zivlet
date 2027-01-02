/// The JSON the tool prints, built by hand so that key order and escaping never change.
enum JSONValue: Sendable, Equatable {
    case string(String)
    case integer(Int64)
    case number(Double)
    case bool(Bool)
    case array([JSONValue])
    /// Printed with its keys sorted.
    case object([String: JSONValue])

    /// Only additive changes keep this number.
    static let schema: Int64 = 1

    var text: String {
        switch self {
        case .string(let text): Self.quoted(text)
        case .integer(let value): String(value)
        case .number(let value): Self.number(value)
        case .bool(let value): value ? "true" : "false"
        case .array(let values): "[" + values.map(\.text).joined(separator: ",") + "]"
        case .object(let members):
            "{"
                + members.sorted { $0.key < $1.key }.map { Self.quoted($0.key) + ":" + $0.value.text }
                .joined(separator: ",") + "}"
        }
    }

    /// The one document on stdout, with its final newline.
    static func envelope(ok: Bool, data: JSONValue) -> String {
        JSONValue.object(["schema": .integer(schema), "ok": .bool(ok), "data": data]).text + "\n"
    }

    /// Whole numbers without ".0"; JSON has no NaN or infinity, so those are null.
    private static func number(_ value: Double) -> String {
        guard value.isFinite else { return "null" }
        return Int64(exactly: value).map(String.init) ?? String(value)
    }

    private static func quoted(_ text: String) -> String {
        "\"" + text.unicodeScalars.reduce(into: "") { $0 += escaped($1) } + "\""
    }

    /// JSON asks only for C0, quotes and backslashes; whatever could drive a terminal is escaped too.
    private static func escaped(_ scalar: Unicode.Scalar) -> String {
        switch scalar {
        case "\"": "\\\""
        case "\\": "\\\\"
        case "\n": "\\n"
        case "\r": "\\r"
        case "\t": "\\t"
        default: TerminalText.isUnsafe(scalar) ? "\\u" + hex(scalar) : String(scalar)
        }
    }

    /// Every unsafe scalar is below U+10000, so four digits are enough.
    private static func hex(_ scalar: Unicode.Scalar) -> String {
        let digits = String(scalar.value, radix: 16)
        return String(repeating: "0", count: max(0, 4 - digits.count)) + digits
    }
}
