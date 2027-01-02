import ZivletCore

/// The words for what an extraction left out.
enum SkippedItemsCopy {
    static let companions = "Mac extras such as tags and custom icons weren't kept."

    private static let otherFileList =
        "This disc has another list of files that Zivlet can't read, so some files may be missing."

    /// Nothing, one sentence with the counts, those about archives that may be incomplete, those about files that were
    /// kept but may not be whole, a quiet one about a Mac's own metadata, or several of them.
    static func notes(_ skipped: SkippedItems) -> [String] {
        let count = listed(skipped)
        let left = count == 1 ? "1 item was" : "\(count) items were"
        return (count > 0 ? ["\(left) left out: \(list(skipped))."] : [])
            + incomplete(skipped[.missingEnd]) + goesOn(skipped[.trailingData])
            + (skipped[.leadingData] > 0 ? [otherBefore] : []) + (skipped[.otherFileList] > 0 ? [otherFileList] : [])
            + renamed(skipped[.renamed]) + unchecked(skipped[.unchecked]) + empty(skipped[.empty])
            + (skipped[.companion] > 0 ? [companions] : [])
    }

    static func nothingExtracted(_ skipped: SkippedItems) -> String {
        if listed(skipped) > 0 { return "Everything in this archive was left out: \(list(skipped))." }
        return skipped[.companion] == 0
            ? "Nothing in this archive could be extracted."
            : "This archive held only Mac metadata, so nothing was extracted."
    }

    private static func incomplete(_ count: Int) -> [String] {
        switch count {
        case 0: []
        case 1: ["The archive has no end mark, so it may be incomplete."]
        default: ["\(count) archives have no end mark, so they may be incomplete."]
        }
    }

    private static func goesOn(_ count: Int) -> [String] {
        switch count {
        case 0: []
        case 1: ["The archive goes on after its end mark. What follows was left out."]
        default: ["\(count) archives go on after their end marks. What follows was left out."]
        }
    }

    private static let otherBefore = "Another archive comes before this one in the same file. It was left out."

    private static func renamed(_ count: Int) -> [String] {
        switch count {
        case 0: []
        case 1: ["1 item's name was already taken, so it got a number. It may be the newer version."]
        default: ["\(count) items' names were already taken, so they got a number. They may be the newer versions."]
        }
    }

    private static func empty(_ count: Int) -> [String] {
        switch count {
        case 0: []
        case 1: ["1 file came out empty. Its contents may be missing."]
        default: ["\(count) files came out empty. Their contents may be missing."]
        }
    }

    private static func unchecked(_ count: Int) -> [String] {
        switch count {
        case 0: []
        case 1: ["1 file couldn't be checked for damage."]
        default: ["\(count) files couldn't be checked for damage."]
        }
    }

    /// What the sentence with the counts names.
    private static func listed(_ skipped: SkippedItems) -> Int { order.reduce(0) { $0 + skipped[$1] } }

    /// "2 Mac metadata files, 1 link".
    private static func list(_ skipped: SkippedItems) -> String {
        order.filter { skipped[$0] > 0 }.map { "\(skipped[$0]) \(noun($0, isOne: skipped[$0] == 1))" }
            .joined(separator: ", ")
    }

    private static let order: [SkippedItems.Reason] = [
        .metadata, .link, .reference, .special, .unsafeName, .longName, .refusedByDisk, .otherPassword,
    ]

    private static func noun(_ reason: SkippedItems.Reason, isOne: Bool) -> String {
        switch reason {
        case .metadata, .companion: isOne ? "Mac metadata file" : "Mac metadata files"
        case .link: isOne ? "link" : "links"
        case .reference: isOne ? "file that only points to another one" : "files that only point to another one"
        case .special: isOne ? "device or pipe" : "devices or pipes"
        case .unsafeName: isOne ? "unsafe name" : "unsafe names"
        case .longName: isOne ? "name that is too long" : "names that are too long"
        case .otherPassword:
            isOne ? "file that is damaged or has another password" : "files that are damaged or have another password"
        case .unchecked: isOne ? "file that couldn't be checked" : "files that couldn't be checked"
        case .missingEnd: isOne ? "missing end mark" : "missing end marks"
        case .trailingData, .leadingData: isOne ? "archive in the same file" : "archives in the same files"
        case .otherFileList: isOne ? "list of files" : "lists of files"
        case .empty: isOne ? "empty file" : "empty files"
        case .renamed: isOne ? "file with a new name" : "files with new names"
        case .refusedByDisk: isOne ? "item the disk refused" : "items the disk refused"
        }
    }
}
