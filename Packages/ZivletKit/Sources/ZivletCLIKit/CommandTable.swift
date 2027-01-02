import ZivletCore

/// The one table of commands: what is not here does not exist, is not in the help and is not in `zivlet tools`.
///
/// To add a command: a `Verb`, its row here, its case in
/// `CommandRequest` and `CommandBuilder`, and its branch in `CommandRunner`.
enum CommandTable {
    static let json = OptionSpec("json", "Print the result as JSON.")
    static let outDir = OptionSpec("out-dir", value: "DIR", "Save in this folder instead of beside each file.")
    static let progress = OptionSpec("progress", value: "ndjson", "Write progress to stderr, one JSON object a line.")
    static let passwordStdin = OptionSpec("password-stdin", "Read the password from the first line of stdin.")
    static let writing = [outDir, json, progress, passwordStdin]
    static let reading = [json, passwordStdin]

    static let all: [CommandSpec] = [
        CommandSpec(
            verb: .convert, summary: "Convert files to another format.", operands: .many(atLeast: 1),
            options: [OptionSpec("to", value: "FORMAT", "The format to make, such as png, mp3 or pdf.")] + writing,
            notes: ["zivlet formats shows what each format can become."],
            example: "zivlet convert photo.heic --to jpg", tool: nil),
        CommandSpec(
            verb: .merge, summary: "Put PDFs together into one, in the order given.", operands: .many(atLeast: 2),
            options: writing, notes: [], example: "zivlet merge cover.pdf report.pdf", tool: .pdfCombine),
        CommandSpec(
            verb: .split, summary: "Cut a PDF into several, one for each page unless you say otherwise.",
            operands: .many(atLeast: 1),
            options: [
                OptionSpec("every", value: "N", "Start a new file every N pages."),
                OptionSpec("pages", value: "RANGES", "One file for each range, such as 1-3,7,10-end."),
                OptionSpec("odd-even", "The odd pages in one file and the even pages in another."),
            ] + writing, notes: [], example: "zivlet split report.pdf --pages 1-3,4-end", tool: .pdfSplit),
        CommandSpec(
            verb: .compress, summary: "Make PDFs smaller.", operands: .many(atLeast: 1),
            options: [
                OptionSpec("level", value: "LEVEL", "lossless, light, balanced or strong."),
                OptionSpec("fit", value: "SIZE", "The best quality that fits in this size, such as 500KB or 2MB."),
            ] + writing,
            notes: [
                "Without --level or --fit it uses balanced, or lossless for a PDF with form fields or a signature.",
                "A locked PDF can't be checked first, so it gets balanced. Use --level lossless if it has either.",
                "A PDF that can't get smaller is left as it is, and that is not an error.",
            ], example: "zivlet compress scan.pdf --fit 2MB", tool: .shrink),
        CommandSpec(
            verb: .extract, summary: "Open archives, such as ZIP, 7z, RAR and TAR, into a folder each.",
            operands: .many(atLeast: 1), options: writing,
            notes: [
                "Name all parts of a RAR set: together they are one archive.",
                "What was left out or couldn't be checked is told on stderr, and in \"notes\" with --json.",
            ], example: "zivlet extract photos.zip", tool: .archiveUnpack),
        CommandSpec(
            verb: .lock, summary: "Save a copy that needs a password to open, of any files and folders.",
            operands: .many(atLeast: 1),
            options: [
                OptionSpec("zip", "Put everything in one locked ZIP, also PDFs and Office files."),
                OptionSpec("zip-each", "Make a locked ZIP of each file or folder."),
            ] + writing,
            notes: [
                "PDF, Word, Excel, PowerPoint and ZIP files are locked as they are. With any other file or a folder",
                "among them, everything goes into one ZIP. The names in a locked ZIP can be read without the password.",
                passwordNote,
            ], example: "zivlet lock contract.pdf", tool: .protect),
        CommandSpec(
            verb: .unlock, summary: "Save a copy without the password, which you need to know.",
            operands: .many(atLeast: 1), options: writing, notes: [passwordNote],
            example: "zivlet unlock contract.pdf", tool: .protect),
        CommandSpec(
            verb: .text, summary: "Print the text in pictures and PDFs.", operands: .many(atLeast: 1),
            options: reading, notes: ["The text is read on this Mac and saved nowhere."],
            example: "zivlet text receipt.jpg", tool: .copyText),
        CommandSpec(
            verb: .qr, summary: "Print what QR codes and barcodes in pictures and PDFs say.",
            operands: .many(atLeast: 1), options: reading, notes: ["Links are printed, never opened."],
            example: "zivlet qr poster.png", tool: .qrScan),
        CommandSpec(
            verb: .info, summary: "Show what a file is: its type, size, pages or length.", operands: .one,
            options: [json], notes: [], example: "zivlet info clip.mp4", tool: nil),
        CommandSpec(
            verb: .formats, summary: "List what can be converted to what.", operands: .none,
            options: [OptionSpec("from", value: "FORMAT", "Only what this format can become."), json], notes: [],
            example: "zivlet formats --from heic", tool: nil),
        CommandSpec(
            verb: .tools, summary: "List the tools and the files they take.", operands: .none,
            options: [OptionSpec("for", value: "FORMAT", "Only the tools for this format."), json], notes: [],
            example: "zivlet tools --for pdf", tool: nil),
    ]

    private static let passwordNote =
        "You are asked for the password, and it does not show as you type. It is never an argument."

    /// The formats a tool's command takes; nil for the commands that are no tool. Compress is the PDF part of the
    /// catalog's tool, the only one that exists yet; lock puts what has no lock of its own in a ZIP.
    static func formats(_ verb: Verb) -> Set<FormatID>? {
        if takesAnything(verb) { return Set(FormatID.allCases) }
        guard let tool = spec(verb).tool else { return nil }
        switch tool {
        case .pdfCombine, .pdfSplit, .shrink: return [.pdf]
        case .archiveUnpack: return ExtractSpec.formats
        default: return ToolCatalog.standard.spec(tool).accepts
        }
    }

    static func takesAnything(_ verb: Verb) -> Bool { verb == .lock }

    static func spec(_ verb: Verb) -> CommandSpec {
        guard let spec = all.first(where: { $0.verb == verb }) else {
            preconditionFailure("The command table has no row for \(verb)")
        }
        return spec
    }
}
