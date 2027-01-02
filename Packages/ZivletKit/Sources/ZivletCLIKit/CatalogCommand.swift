import ZivletCore

/// `zivlet formats` and `zivlet tools`: read from the app's own catalog, so they cannot list what does not exist.
enum CatalogCommand {
    struct FormatRow: Sendable, Equatable {
        let from: String
        let to: [String]
    }

    /// The conversions that run on this Mac, in the catalog's order.
    static func formats(_ available: Set<ConversionPair>, from source: FormatID?) -> [FormatRow] {
        let catalog = ConversionCatalog.standard
        return FormatRegistry.standard.formats.compactMap { format in
            guard source == nil || source == format.id else { return nil }
            let targets = catalog.targets(for: format.id).filter { target in
                available.contains(ConversionPair(source: format.id, target: target))
            }
            return targets.isEmpty ? nil : FormatRow(from: name(format.id), to: targets.map(name))
        }
    }

    static func tools(for format: FormatID?) -> [CommandSpec] {
        CommandTable.all.filter { spec in
            guard let accepted = CommandTable.formats(spec.verb) else { return false }
            return format.map(accepted.contains) ?? true
        }
    }

    static func name(_ format: FormatID) -> String { FormatRegistry.standard.format(format).canonicalExtension }

    static func json(_ rows: [FormatRow]) -> JSONValue {
        .object([
            "formats": .array(
                rows.map { .object(["from": .string($0.from), "to": .array($0.to.map(JSONValue.string))]) })
        ])
    }

    static func json(_ tools: [CommandSpec]) -> JSONValue {
        let rows = tools.map { spec in
            JSONValue.object([
                "name": .string(spec.verb.rawValue), "summary": .string(spec.summary),
                "formats": .array(names(spec).map(JSONValue.string)),
                "minimumFiles": .integer(spec.verb == .merge ? 2 : 1),
            ])
        }
        return .object(["tools": .array(rows)])
    }

    static func names(_ spec: CommandSpec) -> [String] { (CommandTable.formats(spec.verb) ?? []).map(name).sorted() }
}
