import Foundation
import Testing

@testable import ZivletEngineKit

/// Which links of a tree lead somewhere inside it, by their names alone.
@Suite struct LinkTreeTests {
    /// "d/" is a folder, "l -> t" a link, anything else a file. The links that may stay, by path.
    private func kept(_ items: [String], inside top: String? = nil) -> [String] {
        var tree = LinkTree()
        var links: [String] = []
        for item in items {
            let parts = item.components(separatedBy: " -> ")
            if parts.count == 2 {
                if tree.addLink(names(parts[0]), to: Array(parts[1].utf8)) { links.append(parts[0]) }
            } else {
                _ = tree.add(names(item), isFolder: item.hasSuffix("/"))
            }
        }
        return tree.linksInside(top).map { links[$0] }
    }

    private func names(_ path: String) -> [String] { path.split(separator: "/").map(String.init) }

    @Test func aFrameworkKeepsItsLinks() {
        let links = [
            "A.app/F.framework/F -> Versions/Current/F", "A.app/F.framework/Resources -> Versions/Current/Resources",
            "A.app/F.framework/Versions/Current -> A",
        ]
        let files = ["A.app/F.framework/Versions/A/F", "A.app/F.framework/Versions/A/Resources/Info.plist"]
        #expect(kept(files + links, inside: "A.app") == links.map { $0.components(separatedBy: " -> ")[0] })
    }

    @Test(arguments: [
        "a", "./a", "d/../a", "d/b/../../a", "d", "d/", "d//b/c", "..", ".", "../x/a", "up/x/a", "self/a",
        "self/self/self/a", "caf\u{E9}", "cafe\u{301}",
    ])
    func aTargetInTheTreeStays(target: String) {
        #expect(
            kept(["x/a", "x/caf\u{E9}", "x/d/b/c", "x/up -> ..", "x/self -> .", "x/l -> \(target)"]).contains("x/l"),
            "\(target)")
    }

    @Test(arguments: [
        "", "/", "/etc", "/x/a", "../..", "../../x/a", "d/../../../x", "gone", "d/gone/../../a", "a/", "a/.", "a/..",
        "a/../a", "d\\b", "~", "up/..", "up/../x/a", "deep/../../../..", "l", "l/a", "..\u{301}/a", "a\n", "A", "D/b/c",
        "d\u{200C}/b/c", "\u{FF41}",
    ])
    func anyOtherTargetDoesNot(target: String) {
        let tree = ["x/a", "x/d/b/c", "x/up -> ..", "x/deep -> d/b", "x/l -> \(target)"]
        #expect(!kept(tree).contains("x/l"), "\(target)")
    }

    /// After a link, ".." is the folder above the place it leads to: "deep/../../.." looks like one step up, and is not.
    @Test func upAfterALinkStartsWhereItLeads() {
        #expect(kept(["a/b/c/f", "l -> a/b/c", "m -> l/../../b", "n -> l/../../../.."]) == ["l", "m"])
        #expect(kept(["a/b/c/f", "a/b/c/up -> ../..", "a/out -> b/c/up/../.."]) == ["a/b/c/up"])
    }

    @Test func linksToOneAnotherAndLongChainsAreLeftOut() {
        #expect(kept(["f", "a -> b", "b -> a", "c -> c", "d -> a/f"]).isEmpty)
        func chain(_ count: Int) -> [String] { (1...count).map { "l\($0) -> " + ($0 == 1 ? "f" : "l\($0 - 1)") } }
        #expect(kept(["f"] + chain(LinkTree.maxHops)).count == LinkTree.maxHops)
        #expect(kept(["f"] + chain(LinkTree.maxHops + 9)).count == LinkTree.maxHops)
    }

    /// An item published alone gets any name and any place, so a link must not go through the folder around it.
    @Test func aLinkInAnItemPublishedAloneStaysInIt() {
        let tree = [
            "T/a", "T/d/b", "T/ok -> d/../a", "T/d/top -> ..", "T/d/around -> ../../T/a", "T/out -> ..", "l -> T/a",
        ]
        #expect(kept(tree) == ["T/ok", "T/d/top", "T/d/around", "T/out", "l"])
        #expect(kept(tree, inside: "T") == ["T/ok", "T/d/top"])
        #expect(kept(["a", "l -> a"], inside: "l").isEmpty && kept(["a", "l -> a"], inside: "a").isEmpty)
    }

    /// A link that may not stay, and a folder that only holds links, lead nowhere for others.
    @Test func nothingLeadsThroughWhatMayNotBeThere() {
        #expect(kept(["f", "bad -> /etc", "l -> bad", "m -> bad/../f"]).isEmpty)
        #expect(kept(["f", "only/l -> ../f", "m -> only", "n -> only/l", "only/o -> l"]) == ["only/l", "only/o"])
    }

    /// One name on a Mac's disk, whatever its case and its accents are made of.
    @Test func twinsAreOneNameAndTheSecondIsRefused() {
        var tree = LinkTree()
        #expect(tree.add(["Caf\u{E9}"], isFolder: true) && !tree.addLink(["cafe\u{301}"], to: Array("x".utf8)))
        let isInside = tree.addLink(["Cafe\u{301}", "l"], to: [])
        #expect(isInside, "The same accent, composed or not.")
        let isOther = tree.addLink(["CAFE\u{301}", "m"], to: [])
        #expect(!isOther, "Another folder, whose name is taken.")
        #expect(tree.add(["f"], isFolder: false) && !tree.add(["F"], isFolder: false))
        #expect(!tree.add(["f", "x"], isFolder: false) && !tree.addLink(["F", "l"], to: Array("x".utf8)))
    }

    /// The names fold together for Zivlet, and a disk takes the target for the other one of two: the check would go
    /// through the folder, the disk through the link. A target must be the name itself.
    @Test(arguments: [
        ("z\u{3B1}\u{307}\u{345}", "z\u{3B1}\u{307}\u{3B9}", "z\u{3B1}\u{3B9}\u{307}"),
        ("q\u{10A0}", "q\u{10D0}", "q\u{2D00}"),
    ])
    func aTargetNamesItsItemExactly(target: String, link: String, folder: String) {
        let tree = [
            "App/a/b/c/\(folder)/", "App/a/marker", "App/a/b/c/\(link) -> ../../..",
            "App/innocent.txt -> a/b/c/\(target)/../../../marker",
        ]
        #expect(!kept(tree, inside: "App").contains("App/innocent.txt"))
    }

    /// FAT and exFAT take U+F001–F029 for ASCII characters they have no room for, and U+F000 for U+F02A, so "x\u{F022}" is "x:" there.
    @Test(arguments: ["\u{F000}", "\u{F001}", "\u{F022}", "\u{F028}", "\u{F029}", "\u{F02A}"])
    func noLinkGoesByAStandIn(standIn: String) {
        let tree = [
            "App/x\(standIn)/f", "App/f", "App/plain -> f", "App/l\(standIn) -> f", "App/to -> x\(standIn)/f",
            "App/x\(standIn)/l -> ../f", "App/over -> x\(standIn)/../f", "App/through -> to",
        ]
        #expect(kept(tree, inside: "App") == ["App/plain"])
        #expect(kept(["x\u{F02B}/f", "l\u{F8FF} -> x\u{F02B}/f"]) == ["l\u{F8FF}"], "Others stand for nothing.")
    }

    /// As many as an archive of the largest size has, each with four names on its way; and far fewer very long ones.
    @Test func ordinaryLinksFitAndLongOnesShareTheirRoom() {
        let framework = ["F/Versions/A/F", "F/Versions/Current -> A"]
        #expect(kept(framework + (0..<49_000).map { "F/l\($0) -> Versions/Current/F" }).count == 49_001)
        let long = String(repeating: "d/../", count: 119) + "d/f"
        #expect((1...1_000).contains(kept(["d/f"] + (0..<8_000).map { "l\($0) -> \(long)" }).count))
    }

    /// An archive may hold many links with long targets.
    @Test func theWorkIsBounded() {
        let long = Array(repeating: "self", count: 200).joined(separator: "/")
        let tree = ["f"] + (0..<2_000).map { "l\($0) -> \(long)" } + ["self -> ."]
        let start = ContinuousClock.now
        #expect(kept(tree) == ["self"])
        #expect(ContinuousClock.now - start < .seconds(20))
        let wide = (0..<60).map { "\u{1F80}\u{345}\($0)" }.joined(separator: "/")
        let middle = ContinuousClock.now
        #expect(kept(["f"] + (0..<20_000).map { "l\($0) -> \(wide)" }).isEmpty)
        #expect(ContinuousClock.now - middle < .seconds(20))
        #expect(kept(["f", "l -> " + String(repeating: "./", count: 600) + "f"]).isEmpty, "Longer than any path.")
    }
}
