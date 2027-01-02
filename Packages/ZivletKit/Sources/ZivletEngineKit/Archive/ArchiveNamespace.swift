import ZivletCore

/// The names one extraction has used, folder by folder, as a Mac disk sees them: case and normalisation make no
/// difference. Folders that differ only in case are one folder; a file that meets a taken name gets a number.
struct ArchiveNamespace: Sendable {
    /// A name inside one folder. Folders are numbered, so a deep path costs one entry per part, not its whole text.
    private struct Slot: Hashable {
        let folder: Int
        let key: String
    }
    private struct Folder {
        let id: Int
        let name: String
    }

    private static let root = 0
    private static let firstNumber = 2

    private let maxItems: Int
    private var taken: Set<Slot> = []
    /// Each folder under the name the archive gives it, which is not its name on disk when a file came first.
    private var folders: [Slot: Folder] = [:]
    /// The same folders under each name exactly as the archive spells it, so that a deep path is not folded again for
    /// every file in it.
    private var spellings: [Slot: Folder] = [:]
    /// The next number to try, so that many twins do not each start again at 2.
    private var nextNumbers: [Slot: Int] = [:]

    /// How many items got a number because their name was taken.
    private(set) var renamedCount = 0
    /// How many names were folded into keys: the costly step, so tests bound it.
    private(set) var keyCount = 0

    init(maxItems: Int) { self.maxItems = maxItems }

    /// The path of the folder these parts name, made new or met again.
    mutating func folder(_ parts: [String]) throws(JobError) -> [String] { try enter(parts).path }

    /// A new path for the file these parts name.
    mutating func file(_ parts: [String]) throws(JobError) -> [String] {
        guard let name = parts.last else { throw .internalInvariant("An archive entry without a name.") }
        let parent = try enter(parts.dropLast())
        return parent.path + [try claim(name, key: key(name), in: parent.id)]
    }

    /// The path of a link, or nil when something has its name: a link never gets another one.
    mutating func link(_ parts: [String]) throws(JobError) -> [String]? {
        guard let name = parts.last else { throw .internalInvariant("An archive entry without a name.") }
        let parent = try enter(parts.dropLast())
        guard taken.count < maxItems else { throw .unsupportedInput(.tooManyEntries) }
        return taken.insert(Slot(folder: parent.id, key: key(name))).inserted ? parent.path + [name] : nil
    }

    private mutating func enter(_ parts: some Sequence<String>) throws(JobError) -> (id: Int, path: [String]) {
        var id = Self.root
        var path: [String] = []
        for part in parts {
            let folder = try met(part, in: id)
            id = folder.id
            path.append(folder.name)
        }
        return (id, path)
    }

    /// The folder `part` names in folder `id`, made when it is new. A spelling seen before costs no key.
    private mutating func met(_ part: String, in id: Int) throws(JobError) -> Folder {
        let spelling = Slot(folder: id, key: part)
        if let known = spellings[spelling] { return known }
        let partKey = key(part)
        let slot = Slot(folder: id, key: partKey)
        let folder: Folder
        if let known = folders[slot] {
            folder = known
        } else {
            folder = Folder(id: folders.count + 1, name: try claim(part, key: partKey, in: id))
            folders[slot] = folder
        }
        if spellings.count < maxItems { spellings[spelling] = folder }  // Bounded: a folder can have endless spellings.
        return folder
    }

    private mutating func key(_ name: String) -> String {
        keyCount += 1
        return ArchiveNames.key(name)
    }

    private mutating func claim(_ name: String, key nameKey: String, in folder: Int) throws(JobError) -> String {
        guard taken.count < maxItems else { throw .unsupportedInput(.tooManyEntries) }
        if taken.insert(Slot(folder: folder, key: nameKey)).inserted { return name }
        let numbered = NumberedName(name)
        // No name holds "/", so this slot is never a file's.
        let counter = Slot(folder: folder, key: key(numbered.stem + "/" + numbered.ext))
        var number = nextNumbers[counter] ?? Self.firstNumber
        var candidate = numbered.rendered(number)
        while !taken.insert(Slot(folder: folder, key: key(candidate))).inserted {
            number += 1
            candidate = numbered.rendered(number)
        }
        nextNumbers[counter] = number + 1
        renamedCount += 1
        return candidate
    }
}

/// A name that can take a number before its extension and still fit: "a.txt" → "a 2.txt".
private struct NumberedName {
    /// Room for " " and the digits of any number up to `ArchiveLimits.maxEntries`.
    private static let numberBytes = 8
    private static let maxExtensionBytes = 16

    let stem: String
    /// With its dot; empty when there is none.
    let ext: String

    init(_ name: String) {
        let scalars = name.unicodeScalars
        let dot = scalars.lastIndex(of: ".").flatMap { dot in
            dot == scalars.startIndex || scalars[dot...].reduce(0) { $0 + UTF8.width($1) } > Self.maxExtensionBytes
                ? nil : dot
        }
        ext = dot.map { String(scalars[$0...]) } ?? ""
        var stem = scalars[..<(dot ?? scalars.endIndex)]
        var bytes = stem.reduce(0) { $0 + UTF8.width($1) }
        while bytes + ext.utf8.count + Self.numberBytes > ArchiveLimits.maxNameBytes, let last = stem.popLast() {
            bytes -= UTF8.width(last)
        }
        self.stem = String(stem)
    }

    func rendered(_ number: Int) -> String { "\(stem) \(number)\(ext)" }
}
