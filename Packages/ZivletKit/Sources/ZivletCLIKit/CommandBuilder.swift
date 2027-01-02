import ZivletCore

/// Sorted words → a request, with every option's value checked.
enum CommandBuilder {
    static func request(_ verb: Verb, _ words: ParsedWords) throws(UsageError) -> CommandRequest {
        let (files, json) = (words.operands, words.has("json"))
        let fromStdin = words.has("password-stdin")
        switch verb {
        case .convert:
            guard let name = words.options["to"] else { throw UsageError("Say which format with --to.", verb: verb) }
            return .convert(files, to: try format(name, verb), try output(words, verb))
        case .merge: return .merge(files, try output(words, verb))
        case .split: return .split(files, try splitMode(words), try output(words, verb))
        case .compress: return .compress(files, try level(words), try output(words, verb))
        case .extract: return .extract(files, try output(words, verb))
        case .lock: return .lock(files, try lockShape(words), try output(words, verb))
        case .unlock: return .unlock(files, try output(words, verb))
        case .text: return .text(files, json: json, passwordFromStdin: fromStdin)
        case .qr: return .qr(files, json: json, passwordFromStdin: fromStdin)
        case .info: return .info(files[0], json: json)
        case .formats: return .formats(from: try optionalFormat(words.options["from"], verb), json: json)
        case .tools: return .tools(for: try optionalFormat(words.options["for"], verb), json: json)
        }
    }

    private static func output(_ words: ParsedWords, _ verb: Verb) throws(UsageError) -> OutputOptions {
        if let form = words.options["progress"], form != "ndjson" {
            throw UsageError("--progress takes ndjson.", verb: verb)
        }
        if words.options["out-dir"] == "" { throw UsageError("--out-dir needs a value.", verb: verb) }
        return OutputOptions(
            outDir: words.options["out-dir"], json: words.has("json"), streamsProgress: words.has("progress"),
            passwordFromStdin: words.has("password-stdin"))
    }

    private static func optionalFormat(_ name: String?, _ verb: Verb) throws(UsageError) -> FormatID? {
        guard let name else { return nil }
        return try format(name, verb)
    }

    /// A format by any of its file extensions, in any case and with or without the dot.
    static func format(_ name: String, _ verb: Verb) throws(UsageError) -> FormatID {
        let bare = name.hasPrefix(".") ? String(name.dropFirst()) : name
        guard let id = FormatRegistry.standard.formatID(fileName: "x." + bare),
            FormatRegistry.standard.format(id).extensions.contains(bare.lowercased())
        else {
            throw UsageError(
                "Zivlet doesn't know the format \(TerminalText.name(name)). See zivlet formats.", verb: verb,
                exit: .unsupported)
        }
        return id
    }

    private static func splitMode(_ words: ParsedWords) throws(UsageError) -> SplitMode {
        guard ["every", "pages", "odd-even"].count(where: words.has) < 2 else {
            throw UsageError("Use only one of --every, --pages and --odd-even.", verb: .split)
        }
        if let pages = words.options["pages"] { return .ranges(pages) }
        if words.has("odd-even") { return .oddEven }
        guard let every = words.options["every"] else { return .everyPage }
        guard let count = Int(every), count >= 1 else {
            throw UsageError("--every takes a whole number from 1.", verb: .split)
        }
        return .every(count)
    }

    private static func lockShape(_ words: ParsedWords) throws(UsageError) -> LockShape {
        guard !words.has("zip") || !words.has("zip-each") else {
            throw UsageError("Use only one of --zip and --zip-each.", verb: .lock)
        }
        return words.has("zip") ? .oneZIP : words.has("zip-each") ? .zipEach : .asFits
    }

    private static func level(_ words: ParsedWords) throws(UsageError) -> CompressLevel? {
        switch (words.options["level"], words.options["fit"]) {
        case (nil, nil): return nil
        case (_?, _?): throw UsageError("Use only one of --level and --fit.", verb: .compress)
        case (nil, let size?):
            guard let bytes = bytes(size) else {
                throw UsageError("--fit takes a size from 1KB to 512MB, such as 500KB or 2MB.", verb: .compress)
            }
            return .fitUnder(bytes: bytes)
        case (let name?, nil):
            let levels: [String: CompressLevel] = [
                "lossless": .lossless, "light": .light, "balanced": .balanced, "strong": .strong,
            ]
            guard let level = levels[name.lowercased()] else {
                throw UsageError("--level takes lossless, light, balanced or strong.", verb: .compress)
            }
            return level
        }
    }

    /// "500KB", "2MB" or plain bytes, in the decimal units Finder shows.
    private static func bytes(_ text: String) -> Int64? {
        let lowered = text.lowercased()
        let units: [(String, Int64)] = [("kb", 1_000), ("mb", 1_000_000)]
        let unit = units.first { lowered.hasSuffix($0.0) }
        guard let number = Int64(unit == nil ? lowered : String(lowered.dropLast(2))) else { return nil }
        let (bytes, overflow) = number.multipliedReportingOverflow(by: unit?.1 ?? 1)
        return !overflow && CompressLevel.fitBytes.contains(bytes) ? bytes : nil
    }
}
