/// Names of a cpio that share one file (the "newc" form): the contents come with the last of them, and the names before it
/// are written with a size of zero. They wait here until those contents, or the archive's end, arrive.
struct LateContents<Name> {
    private struct Group {
        var names: [Name]
        /// How many names of the file the archive has not shown yet.
        var missing: Int
    }

    /// By the path of the first name, which is the one that libarchive gives for the others.
    private var groups: [String: Group] = [:]

    mutating func begin(_ name: Name, path: String, linkCount: Int) {
        groups[path] = Group(names: [name], missing: linkCount - 1)
    }

    /// Another name without contents. False when nothing waits under that path: then the contents came before.
    mutating func add(_ name: Name, to path: String) -> Bool {
        guard let group = groups[path] else { return false }
        groups[path] = Group(names: group.names + [name], missing: group.missing - 1)
        return true
    }

    /// The contents are there: the names that waited for them.
    mutating func take(_ path: String) -> [Name] { groups.removeValue(forKey: path)?.names ?? [] }

    /// At the end, the names whose file has no contents in the archive. When all of its names are there, it is an empty
    /// file; otherwise the contents may have been with one that is not.
    func rest() -> (empty: [Name], unknown: [Name]) {
        let empty = groups.values.filter { $0.missing <= 0 }.flatMap(\.names)
        return (empty, groups.values.filter { $0.missing > 0 }.flatMap(\.names))
    }
}
