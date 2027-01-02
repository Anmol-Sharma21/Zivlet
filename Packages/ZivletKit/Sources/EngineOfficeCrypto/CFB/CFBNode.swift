/// What goes into a container: storages and streams by name.
indirect enum CFBNode: Sendable {
    case storage(CFBName, [CFBNode])
    /// A stream of fewer than 4,096 bytes.
    case stream(CFBName, [UInt8])
    /// The stream whose bytes went through the writer's sink.
    case largeStream(CFBName)

    var name: CFBName {
        switch self {
        case .storage(let name, _), .stream(let name, _), .largeStream(let name): name
        }
    }

    fileprivate var children: [CFBNode] {
        if case .storage(_, let children) = self { children } else { [] }
    }
}

/// The directory's entries in file order, linked to each other but without their sectors yet.
struct CFBDirectoryPlan {
    /// One entry after the root: its node and its links.
    struct Entry {
        let node: CFBNode
        let isRed: Bool
        let left: UInt32
        let right: UInt32
        /// Set when the children of a storage get their places.
        fileprivate(set) var child = CFBSector.noStream
    }

    /// The root's child.
    private(set) var rootChild = CFBSector.noStream
    /// The entries from place 1 on; place 0 is the root.
    private(set) var entries: [Entry] = []

    init(root: [CFBNode]) throws(CFBError) {
        rootChild = try add(root)
    }

    /// Gives `nodes` the next places, side by side, then does the same below each of them. Returns the link to the
    /// node at the top of their tree.
    private mutating func add(_ nodes: [CFBNode]) throws(CFBError) -> UInt32 {
        let sorted = nodes.sorted { $0.name < $1.name }
        guard zip(sorted, sorted.dropFirst()).allSatisfy({ $0.name < $1.name }) else { throw .name }
        let tree = CFBSiblingTree.build(count: sorted.count)
        let first = entries.count
        func link(_ node: Int?) -> UInt32 { node.map { UInt32(first + $0 + 1) } ?? CFBSector.noStream }

        entries += zip(sorted, tree.nodes).map { node, place in
            Entry(node: node, isRed: place.isRed, left: link(place.left), right: link(place.right))
        }
        for (offset, node) in sorted.enumerated() where !node.children.isEmpty {
            let child = try add(node.children)
            entries[first + offset].child = child
        }
        return link(tree.root)
    }
}
