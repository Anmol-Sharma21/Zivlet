import Testing

@testable import EngineOfficeCrypto

/// The red-black tree over a storage's children ([MS-CFB] 2.6.4), as we build it and as we walk a file's.
@Suite("Compound file sibling trees")
struct CFBSiblingTreeTests {
    /// `count` names in directory order, of several lengths.
    static func names(_ count: Int) throws -> [CFBName] {
        try (0..<count).map { try CFBName("n" + String($0 * 7)) }.sorted()
    }

    /// A root at 0 and one stream per name after it, linked as the tree says.
    static func table(_ names: [CFBName]) -> [CFBDirectoryEntry] {
        let tree = CFBSiblingTree.build(count: names.count)
        func link(_ node: Int?) -> UInt32 { node.map { UInt32($0 + 1) } ?? CFBSector.noStream }
        let root = CFBDirectoryEntry(kind: .root, name: try? CFBName("Root Entry"), child: link(tree.root))
        return [root]
            + zip(names, tree.nodes).map { name, node in
                CFBDirectoryEntry(
                    kind: .stream, name: name, isRed: node.isRed, left: link(node.left), right: link(node.right))
            }
    }

    /// The names in order, and the number of black nodes on every way down; nil when the rules are broken.
    static func check(_ tree: CFBSiblingTree, _ node: Int?, parentIsRed: Bool) -> (order: [Int], blacks: Int)? {
        guard let node else { return ([], 1) }
        let here = tree.nodes[node]
        guard !(parentIsRed && here.isRed),
            let left = check(tree, here.left, parentIsRed: here.isRed),
            let right = check(tree, here.right, parentIsRed: here.isRed), left.blacks == right.blacks
        else { return nil }
        return (left.order + [node] + right.order, left.blacks + (here.isRed ? 0 : 1))
    }

    @Test(arguments: 0...200)
    func everyTreeIsAValidRedBlackTree(_ count: Int) throws {
        let tree = CFBSiblingTree.build(count: count)
        let checked = try #require(Self.check(tree, tree.root, parentIsRed: false))
        #expect(checked.order == Array(0..<count))
        #expect(tree.root.map { tree.nodes[$0].isRed } != true)

        let names = try Self.names(count)
        let table = Self.table(names)
        let walked = try CFBSiblingTree.children(of: 0, in: table)
        #expect(walked.compactMap { table[$0].name } == names)
    }

    @Test func aFullTreeIsAllBlack() {
        #expect(CFBSiblingTree.build(count: 7).nodes.allSatisfy { !$0.isRed })
        #expect(CFBSiblingTree.build(count: 6).nodes.filter(\.isRed).count == 3)
    }

    /// Three streams under the root, with `change` applied to the table.
    func refused(_ change: (inout [CFBDirectoryEntry]) throws -> Void) throws {
        var table = Self.table(try Self.names(3))
        try change(&table)
        #expect(throws: CFBError.directoryLinks) { try CFBSiblingTree.children(of: 0, in: table) }
    }

    func leaf(left: UInt32 = CFBSector.noStream, right: UInt32 = CFBSector.noStream) throws -> CFBDirectoryEntry {
        CFBDirectoryEntry(kind: .stream, name: try CFBName("leaf"), left: left, right: right)
    }

    @Test func aLinkPastTheTableIsRefused() throws {
        try refused { $0[1] = try leaf(left: 4) }
        try refused { $0[3] = try leaf(right: 0xFFFF_FFFE) }
    }

    @Test func aLoopIsRefused() throws {
        try refused { $0[1] = try leaf(right: 2) }
        try refused { $0[1] = try leaf(left: 1) }
    }

    @Test func theRootOrAnUnusedEntryAsAChildIsRefused() throws {
        try refused { $0[1] = try leaf(left: 0) }
        try refused { $0[1] = .unused }
    }

    @Test func aStreamHasNoChildren() throws {
        #expect(try CFBSiblingTree.children(of: 1, in: Self.table(Self.names(3))) == [])
    }

    @Test func moreEntriesThanTheLimitAreRefused() throws {
        let table = Self.table(try Self.names(OfficeLimits.directoryEntries))
        #expect(throws: CFBError.tooManyEntries) { try CFBSiblingTree.children(of: 0, in: table) }
    }
}
