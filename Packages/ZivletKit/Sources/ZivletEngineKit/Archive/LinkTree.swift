import Darwin
import ZivletCore

/// Which symbolic links of a tree may be in it: those that lead to an item of the tree, and on their way
/// never leave it. Names alone decide here, through other links too; `LinkDisk` then asks the disk. The engine that
/// writes a tree and the app that publishes it use this same code.
///
/// A target must name each item exactly, give or take how accents are composed, which every Mac disk sees through.
/// Disks also take other names for an item, each by its own rules; what such a target means is never guessed. No link
/// with a stand-in of exFAT and FAT (`ArchiveNames.hasStandIn`) in its path or target stays, on any disk: the tree may be
/// copied to such a drive later.
public struct LinkTree: Sendable {
    /// Links on the way to one target, its own included. The system allows 32, and a link of the user's own may come before.
    static let maxHops = 16
    /// Names on the way, with those of the links in between.
    private static let maxSteps = 256
    /// The same for all links together: 50,000 ordinary links with four names each, and three seconds on a disk.
    private static let maxStepsOfAll = 200_000

    /// `String` compares by canonical equivalence and by nothing else.
    private struct Slot: Hashable {
        let folder: Int
        let name: String
    }

    private enum Node {
        /// `isSure`: something other than a link is in it, or it was added itself.
        case folder(Int, isSure: Bool)
        case file
        case link(Int)
    }

    private enum Step {
        case here, up
        case name(String)
    }

    /// One step on the way of a link, for who wants to take it on the disk. Names are as the target has them.
    enum Stop {
        case up(Int)
        case folder(Int, name: String)
        case link(Int, name: String)
        case file(name: String, in: Int)
    }

    private struct Link {
        let folder: Int
        let name: String
        let target: [UInt8]
        /// Nil for a target that is no relative path, and for a link with a stand-in.
        let steps: [Step]?
    }

    static let root = 0
    private var nodes: [Slot: Node] = [:]
    /// The names in use, folded (`ArchiveNames.key`).
    private var taken: Set<Slot> = []
    /// The folder around each folder and its name there; the root is its own.
    private var folders = [(parent: root, name: "")]
    private var links: [Link] = []
    /// Items come folder by folder.
    private var last: (names: ArraySlice<String>, folder: Int)?

    public init() {}

    /// Adds a file or a folder, with the folders around it. False when its name, or one in its path, is another item's.
    public mutating func add(_ names: [String], isFolder: Bool) -> Bool {
        if isFolder { return enter(names[...], isSure: true) != nil }
        guard let name = names.last, let folder = around(names) else { return false }
        return take(Slot(folder: folder, name: name), .file)
    }

    /// Adds a link; the first is number 0. False when its name, or one in its path, is another item's.
    public mutating func addLink(_ names: [String], to target: [UInt8]) -> Bool {
        guard let name = names.last, let folder = enter(names.dropLast(), isSure: false),
            take(Slot(folder: folder, name: name), .link(links.count))
        else { return false }
        let texts = names + [String(decoding: target, as: UTF8.self)]
        let steps = texts.contains(where: ArchiveNames.hasStandIn) ? nil : Self.steps(target)
        links.append(Link(folder: folder, name: name, target: target, steps: steps))
        return true
    }

    /// The numbers of the links that may stay. With `top`, those inside this one item of the root: it is published
    /// without the folder around it, so a link may not use that. Those in `refused` are not there, for others either.
    public func linksInside(_ top: String? = nil, without refused: Set<Int> = []) -> [Int] {
        var scope = Self.root
        if let top {
            guard case .folder(let folder, _) = nodes[Slot(folder: Self.root, name: top)] else { return [] }
            scope = folder
        }
        var room = Self.maxStepsOfAll
        return links.indices.filter { number in
            guard !refused.contains(number), isIn(scope, links[number].folder) else { return false }
            return follow(number, inside: scope, without: refused, room: &room) { _ in true }
        }
    }

    /// Takes the way of one link step by step. False when it may not stay, or as soon as `visit` says so.
    func follow(
        _ number: Int, inside scope: Int = root, without refused: Set<Int> = [], room: inout Int,
        _ visit: (Stop) -> Bool
    ) -> Bool {
        guard let steps = links[number].steps else { return false }
        var folder = links[number].folder
        var isAtFile = false
        var rest = Array(steps.reversed())
        var (hops, count) = (1, 0)
        while let step = rest.popLast() {
            count += 1
            room -= 1
            guard !isAtFile, room >= 0 else { return false }
            let name: String
            switch step {
            case .here: continue
            case .up:
                guard folder != scope else { return false }
                folder = folders[folder].parent
                guard visit(.up(folder)) else { return false }
                continue
            case .name(let next): name = next
            }
            switch nodes[Slot(folder: folder, name: name)] {
            case .folder(let next, isSure: true):
                folder = next
                guard visit(.folder(next, name: name)) else { return false }
            case .file:
                isAtFile = true
                guard visit(.file(name: name, in: folder)) else { return false }
            case .link(let next):
                hops += 1
                guard hops <= Self.maxHops, !refused.contains(next), let more = links[next].steps,
                    count + rest.count + more.count <= Self.maxSteps, visit(.link(next, name: name))
                else { return false }
                rest += more.reversed()
            case .folder, nil: return false
            }
        }
        return true
    }

    // MARK: Where things are

    func folder(of link: Int) -> Int { links[link].folder }

    func target(of link: Int) -> [UInt8] { links[link].target }

    func path(ofLink link: Int) -> String { path(of: links[link].name, in: links[link].folder) }

    func path(of name: String, in folder: Int) -> String {
        let around = path(ofFolder: folder)
        return around.isEmpty ? name : around + "/" + name
    }

    /// Empty for the root.
    func path(ofFolder folder: Int) -> String {
        var names: [String] = []
        var folder = folder
        while folder != Self.root {
            names.append(folders[folder].name)
            folder = folders[folder].parent
        }
        return names.reversed().joined(separator: "/")
    }

    private func isIn(_ scope: Int, _ folder: Int) -> Bool {
        var folder = folder
        while folder != scope, folder != Self.root { folder = folders[folder].parent }
        return folder == scope
    }

    // MARK: Building

    private static func steps(_ target: [UInt8]) -> [Step]? {
        let slash = UInt8(ascii: "/")
        guard !target.isEmpty, target.count < Int(PATH_MAX), target.first != slash,
            String(validating: target, as: UTF8.self) != nil
        else { return nil }
        let parts = target.split(separator: slash, maxSplits: maxSteps, omittingEmptySubsequences: false)
        guard parts.count <= maxSteps else { return nil }
        // Nothing between two slashes, or after the last one, is the folder itself.
        return parts.map { part in
            if part.isEmpty || part.elementsEqual(".".utf8) { return .here }
            if part.elementsEqual("..".utf8) { return .up }
            return .name(String(decoding: part, as: UTF8.self))
        }
    }

    private mutating func take(_ slot: Slot, _ node: Node) -> Bool {
        let key = Slot(folder: slot.folder, name: ArchiveNames.key(slot.name))
        guard taken.insert(key).inserted else { return false }
        nodes[slot] = node
        return true
    }

    private mutating func around(_ names: [String]) -> Int? {
        let folders = names.dropLast()
        if let last, last.names == folders { return last.folder }
        guard let folder = enter(folders, isSure: true) else { return nil }
        last = (folders, folder)
        return folder
    }

    /// The folder these names lead to, made when it is new.
    private mutating func enter(_ names: ArraySlice<String>, isSure: Bool) -> Int? {
        var folder = Self.root
        for name in names {
            let slot = Slot(folder: folder, name: name)
            switch nodes[slot] {
            case .folder(let known, let wasSure):
                if isSure, !wasSure { nodes[slot] = .folder(known, isSure: true) }
                folder = known
            case nil:
                guard take(slot, .folder(folders.count, isSure: isSure)) else { return nil }
                folders.append((parent: folder, name: name))
                folder = folders.count - 1
            case .file, .link: return nil
            }
        }
        return folder
    }
}
