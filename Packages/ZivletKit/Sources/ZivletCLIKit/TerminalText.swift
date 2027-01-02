/// Text from files and file names, made safe to show in a terminal: a name or a scanned code may hold escape
/// sequences that recolour, retitle or rewrite the screen, or marks that turn its reading direction around. Those
/// are spelled out as in Swift source (`\n`, `\u{1B}`); everything else, emoji included, stays as it is.
enum TerminalText {
    /// For one line: no line break survives.
    static func name(_ text: String) -> String { escape(text, keeping: []) }

    /// For text whose lines and tabs are its own.
    static func content(_ text: String) -> String { escape(text, keeping: ["\n", "\t"]) }

    private static func escape(_ text: String, keeping kept: Set<Unicode.Scalar>) -> String {
        guard text.unicodeScalars.contains(where: { isUnsafe($0) && !kept.contains($0) }) else { return text }
        return text.unicodeScalars.reduce(into: "") { result, scalar in
            if isUnsafe(scalar), !kept.contains(scalar) {
                result += spelled(scalar)
            } else {
                result.unicodeScalars.append(scalar)
            }
        }
    }

    /// Controls (C0, DEL, C1), line and paragraph separators, and the direction marks. The joiners that emoji and
    /// Indic scripts need are format characters too, and are harmless.
    static func isUnsafe(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .lineSeparator, .paragraphSeparator: true
        default: scalar.properties.isBidiControl
        }
    }

    private static func spelled(_ scalar: Unicode.Scalar) -> String {
        switch scalar {
        case "\n": "\\n"
        case "\r": "\\r"
        case "\t": "\\t"
        default: "\\u{" + String(scalar.value, radix: 16, uppercase: true) + "}"
        }
    }
}
