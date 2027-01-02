/// The red-black tree that links the children of one storage ([MS-CFB] 2.6.4).
struct CFBSiblingTree: Equatable, Sendable {
    /// A node's links, as places in the list the tree was built from.
    struct Node: Equatable, Sendable {
        let left: Int?
        let right: Int?
        let isRed: Bool
    }

    let root: Int?
    /// One per name, in the names' order.
    let nodes: [Node]

    /// A balanced tree over `count` names already in directory order. The middle name is the root, so every level but
    /// the last is full; the nodes of an unfilled last level are red and all others black, which gives every way down
    /// the same number of black nodes.
    static func build(count: Int) -> CFBSiblingTree {
        let levels = Int.bitWidth - count.leadingZeroBitCount
        let lastIsFull = count == (1 << levels) - 1
        var nodes = [Node](repeating: Node(left: nil, right: nil, isRed: false), count: count)

        func link(_ range: Range<Int>, level: Int) -> Int? {
            guard !range.isEmpty else { return nil }
            let middle = range.lowerBound + range.count / 2
            nodes[middle] = Node(
                left: link(range.lowerBound..<middle, level: level + 1),
                right: link((middle + 1)..<range.upperBound, level: level + 1),
                isRed: level == levels && !lastIsFull)
            return middle
        }
        return CFBSiblingTree(root: link(0..<count, level: 1), nodes: nodes)
    }

    /// The children of the storage or root at `parent`, in the tree's order, as places in `entries`. The tree comes
    /// from a file, so every link is checked: it must stay in the table, reach each entry once, and never lead to the
    /// root or an unused entry. The order and the colours of a file's tree are not checked; lookups do not need them.
    static func children(of parent: Int, in entries: [CFBDirectoryEntry]) throws(CFBError) -> [Int] {
        guard entries.count <= OfficeLimits.directoryEntries else { throw .tooManyEntries }
        guard entries.indices.contains(parent) else { throw .directoryLinks }
        guard entries[parent].kind != .stream, entries[parent].kind != .unused else { return [] }

        var seen = Set<Int>()
        var found: [Int] = []
        var ancestors: [Int] = []
        var next = try child(entries[parent].child, in: entries, seen: &seen)
        while next != nil || !ancestors.isEmpty {
            if let node = next {
                ancestors.append(node)
                next = try child(entries[node].left, in: entries, seen: &seen)
            } else {
                let node = ancestors.removeLast()
                found.append(node)
                next = try child(entries[node].right, in: entries, seen: &seen)
            }
        }
        return found
    }

    /// Where `link` leads, or nil when it is missing.
    private static func child(
        _ link: UInt32, in entries: [CFBDirectoryEntry], seen: inout Set<Int>
    ) throws(CFBError) -> Int? {
        guard link != CFBSector.noStream else { return nil }
        let place = Int(link)
        guard place > 0, place < entries.count, seen.insert(place).inserted else { throw .directoryLinks }
        guard entries[place].kind == .stream || entries[place].kind == .storage else { throw .directoryLinks }
        return place
    }
}
