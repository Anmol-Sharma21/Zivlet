import ZivletCore

/// The commands, in the order `zivlet --help` lists them.
enum Verb: String, Sendable, CaseIterable, Equatable {
    case convert, merge, split, compress, extract, lock, unlock, text, qr, info, formats, tools
}

/// One `--option`; `value` names what follows it, and is nil for a switch.
struct OptionSpec: Sendable, Equatable {
    let name: String
    let value: String?
    let help: String

    init(_ name: String, value: String? = nil, _ help: String) {
        self.name = name
        self.value = value
        self.help = help
    }
}

/// What a command takes without a `--`.
enum Operands: Sendable, Equatable {
    case none
    case one
    case many(atLeast: Int)
}

/// Everything the parser and the help need to know about a command.
struct CommandSpec: Sendable, Equatable {
    let verb: Verb
    let summary: String
    let operands: Operands
    let options: [OptionSpec]
    let notes: [String]
    let example: String
    /// The catalog's tool this command runs; nil for the commands that are no tool.
    let tool: ToolID?
}
