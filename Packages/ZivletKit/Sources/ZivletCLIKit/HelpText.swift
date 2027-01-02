/// What `--help` prints, made from `CommandTable` so the two cannot differ.
enum HelpText {
    static func overview() -> String {
        let commands = CommandTable.all.map { ($0.verb.rawValue, $0.summary) }
        return """
            Zivlet converts files and works on PDFs, on this Mac only. Your original files are never changed.

            Usage: zivlet COMMAND [FILES] [OPTIONS]

            Commands:
            \(table(commands))

            Options:
            \(table([("--help", "Show this, or a command's own help."), ("--version", "Show the version.")]))

            Exit codes:
            \(table(exitCodes))

            Put -- before file names that begin with a dash.

            """
    }

    static func command(_ verb: Verb) -> String {
        let spec = CommandTable.spec(verb)
        let options = spec.options.map { option in
            ("--" + option.name + (option.value.map { " " + $0 } ?? ""), option.help)
        }
        let notes = spec.notes.isEmpty ? "" : "\n" + spec.notes.joined(separator: "\n") + "\n"
        return """
            Usage: zivlet \(verb.rawValue)\(operands(spec.operands)) [OPTIONS]

            \(spec.summary)
            \(notes)
            Options:
            \(table(options + [("--help", "Show this.")]))

            Example:
              \(spec.example)

            """
    }

    private static let exitCodes = [
        ("0", "Everything worked."), ("1", "Some files failed; the others are saved."),
        ("2", "The command was typed wrong; nothing ran."), ("3", "Zivlet can't convert that format."),
        ("130", "Cancelled."),
    ]

    private static func operands(_ operands: Operands) -> String {
        switch operands {
        case .none: ""
        case .one: " FILE"
        case .many: " FILES"
        }
    }

    private static func table(_ rows: [(String, String)]) -> String {
        let width = (rows.map(\.0.count).max() ?? 0) + 2
        return rows.map { name, help in
            "  " + name + String(repeating: " ", count: width - name.count) + help
        }.joined(separator: "\n")
    }
}
