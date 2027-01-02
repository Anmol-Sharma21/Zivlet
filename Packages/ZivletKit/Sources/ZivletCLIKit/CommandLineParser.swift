import ZivletCore

/// The words of one command, sorted into options and file names but not yet understood.
struct ParsedWords: Sendable, Equatable {
    var operands: [String] = []
    /// By option name; a switch has an empty value.
    var options: [String: String] = [:]

    func has(_ name: String) -> Bool { options[name] != nil }
}

/// A small parser for what the tool needs (swift-argument-parser is not a dependency of Zivlet): `--name value`,
/// `--name=value`, switches, `--`, `-h` and `--help`. Options and file names may come in any order.
enum CommandLineParser {
    static func parse(_ arguments: [String]) throws(UsageError) -> CommandRequest {
        guard let first = arguments.first else { throw UsageError("Say what to do. See zivlet --help.") }
        let rest = Array(arguments.dropFirst())
        switch first {
        case "--help", "-h": return .help(nil)
        case "help": return .help(rest.first.flatMap(Verb.init))
        case "--version": return .version
        default: break
        }
        guard let verb = Verb(rawValue: first) else {
            throw UsageError("Unknown command \(TerminalText.name(first)). See zivlet --help.")
        }
        if asksForHelp(rest) { return .help(verb) }
        let words = try sort(rest, by: CommandTable.spec(verb))
        return try CommandBuilder.request(verb, words)
    }

    /// Help wins over every mistake, but a file after `--` may be called `--help`.
    private static func asksForHelp(_ words: [String]) -> Bool {
        words.prefix { $0 != "--" }.contains { $0 == "--help" || $0 == "-h" }
    }

    private static func sort(_ words: [String], by spec: CommandSpec) throws(UsageError) -> ParsedWords {
        var parsed = ParsedWords()
        var rest = words[...]
        while let word = rest.popFirst() {
            if word == "--" {
                parsed.operands += rest
                break
            }
            guard word.hasPrefix("-"), word != "-" else {
                parsed.operands.append(word)
                continue
            }
            let (option, value) = try option(word, spec, &rest)
            guard !parsed.has(option.name) else {
                throw UsageError("--\(option.name) is given twice.", verb: spec.verb)
            }
            parsed.options[option.name] = value
        }
        try check(parsed.operands, spec)
        return parsed
    }

    /// Whether the words ask for JSON, also when they cannot be understood otherwise.
    static func asksForJSON(_ words: [String]) -> Bool { words.prefix { $0 != "--" }.contains("--json") }

    private static func option(
        _ word: String, _ spec: CommandSpec, _ rest: inout ArraySlice<String>
    ) throws(UsageError) -> (OptionSpec, String) {
        let parts = word.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let name = parts[0].hasPrefix("--") ? String(parts[0].dropFirst(2)) : nil
        // Said before "unknown option", because people will try it, and it must never become one.
        guard name != "password" else { throw UsageError(passwordArgument, verb: spec.verb) }
        guard let option = spec.options.first(where: { $0.name == name }) else { throw unknown(parts[0], spec.verb) }
        let typed = parts.count == 2 ? parts[1] : nil
        guard option.value != nil else {
            guard typed == nil else { throw UsageError("--\(option.name) takes no value.", verb: spec.verb) }
            return (option, "")
        }
        guard let value = typed ?? rest.popFirst() else {
            throw UsageError("--\(option.name) needs a value.", verb: spec.verb)
        }
        return (option, value)
    }

    /// Only the option's name is repeated: what follows its `=`, or is glued to a short one, may be private.
    private static func unknown(_ name: String, _ verb: Verb) -> UsageError {
        let isLong = name.hasPrefix("--")
        let shown = TerminalText.name(isLong ? name : String(name.prefix(2)))
        let hint = isLong ? "" : " Put -- before file names that begin with a dash."
        return UsageError("Unknown option \(shown).\(hint)", verb: verb)
    }

    private static let passwordArgument =
        "A password can't be an argument, because other programs can read it there. "
        + "Use --password-stdin, or leave it out to be asked."

    private static func check(_ operands: [String], _ spec: CommandSpec) throws(UsageError) {
        switch spec.operands {
        case .none where !operands.isEmpty: throw UsageError("This command takes no file names.", verb: spec.verb)
        case .one where operands.count != 1: throw UsageError("Name one file.", verb: spec.verb)
        case .many(let least) where operands.count < least:
            throw UsageError("Name at least \(least == 1 ? "one file" : "\(least) files").", verb: spec.verb)
        default: break
        }
        guard !operands.contains("") else { throw UsageError("A file name is empty.", verb: spec.verb) }
    }
}
