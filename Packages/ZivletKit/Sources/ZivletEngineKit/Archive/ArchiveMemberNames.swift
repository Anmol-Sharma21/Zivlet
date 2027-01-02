import Foundation

/// How files and folders of a Mac are named in an archive made from them. What the disk allows and a path in an archive
/// does not ("\" is a separator to other readers) becomes "-", as Zivlet would refuse or change it when it reads it back.
public enum ArchiveMemberNames {
    private static let finderFile = ".DS_Store"
    private static let movePrefix = "move-"
    private static let heldSuffix = ".out"
    private static let firstNumber = 2
    private static let replacement: Unicode.Scalar = "-"
    /// With these a name can be one that exFAT and FAT lose (`ArchiveNames.isLostOnFAT`).
    private static let losing: Set<Unicode.Scalar> = ["\u{F000}", "\u{F029}", "\u{F02A}"]

    /// `name` as one part of an entry's path, as the disk spells it (the policy makes it NFC).
    public static func entryName(_ name: String) -> String {
        let scalars = Array(name.unicodeScalars)
        let hasDriveLetter = scalars.count == 2 && scalars[1] == ":" && scalars[0].properties.isAlphabetic
        let isLost = ArchiveNames.isLostOnFAT(name)
        let safe = scalars.enumerated().map { index, scalar -> Unicode.Scalar in
            let isRefused =
                scalar == "\\" || scalar.properties.generalCategory == .control || (index == 1 && hasDriveLetter)
                || (isLost && losing.contains(scalar))
            return isRefused ? replacement : scalar
        }
        return String(String.UnicodeScalarView(safe))
    }

    /// The names of the dropped items at the top of the archive, in order. Two folders of one name would become one, so
    /// the second gets a number; the policy numbers files by itself.
    public static func tops(_ items: [(name: String, isFolder: Bool)]) -> [String] {
        var taken: Set<String> = []
        return items.map { item in
            let name = entryName(item.name)
            guard item.isFolder else { return name }
            var (free, number) = (name, firstNumber)
            while !taken.insert(ArchiveNames.key(free)).inserted {
                free = "\(name) \(number)"
                number += 1
            }
            return free
        }
    }

    /// What an archive made by Zivlet leaves out without a word: Finder's own file, and the staging folder of
    /// a job, or the unfinished copy of a move, that runs beside the items. Files that look like macOS's metadata may be the user's, so the policy, which
    /// leaves them out, counts them.
    public static func isLeftOut(_ name: String) -> Bool {
        name == finderFile || isWorkFolder(name)
    }

    /// `.zivlet-<ID>` with the app's `.out` beside it, and `.zivlet-move-<ID>`. Any other name like these is the user's.
    private static func isWorkFolder(_ name: String) -> Bool {
        guard name.hasPrefix(JobWorkspace.stagingFolderPrefix) else { return false }
        let rest = name.dropFirst(JobWorkspace.stagingFolderPrefix.count)
        let id = rest.hasPrefix(movePrefix) ? rest.dropFirst(movePrefix.count) : rest
        return UUID(uuidString: String(id)) != nil
            || rest.hasSuffix(heldSuffix) && UUID(uuidString: String(rest.dropLast(heldSuffix.count))) != nil
    }
}
