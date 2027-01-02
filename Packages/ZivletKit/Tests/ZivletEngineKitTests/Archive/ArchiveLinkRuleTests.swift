import Foundation
import Testing
import ZivletCore

@testable import ZivletEngineKit

/// Symbolic links of an archive, as the policy places them; where they may lead is in `LinkTreeTests`.
@Suite struct ArchiveLinkRuleTests {
    /// What is kept as "path -> target", and everything that was left out.
    private func finish(_ entries: [ArchiveEntry], isPublished: Bool = false, without refused: Set<String> = [])
        throws -> (links: [String], numbers: [Int], skipped: SkippedItems)
    {
        var policy = ArchiveEntryPolicy(root: .sampleRoot)
        var written: [ArchiveDestination] = []
        for entry in entries {
            switch try policy.decide(entry) {
            case .write(let place), .copy(_, let place):
                if !refused.contains(place.relativePath) { written.append(place) }
            case .link, .skip: break
            }
        }
        let links = try policy.finishLinks(among: written, isPublished: isPublished) { _, _ in [] }
        return (links.map { "\($0.destination.relativePath) -> \($0.target)" }, links.map(\.number), policy.skipped)
    }

    @Test func aLinkKeepsItsTargetAsWritten() throws {
        let found = try finish([
            .symlink("d/l", to: "../d//./a"), .file("d/a"), .symlink("m", to: "d/"), .symlink("n", to: "cafe\u{301}"),
            .file("caf\u{E9}"),
        ])
        #expect(found.links == ["d/l -> ../d//./a", "m -> d/", "n -> caf\u{E9}"] && found.skipped.isEmpty)
        #expect(found.links.last.map { Array($0.utf8) } == Array("n -> caf\u{E9}".utf8), "Spelled as the name is.")
    }

    @Test func anEncryptedOrEmptyLinkIsLeftOut() throws {
        let locked = ArchiveEntry(path: Array("l".utf8), kind: .symlink, linkTarget: Array("a".utf8), isEncrypted: true)
        let found = try finish([
            .file("a"), locked, ArchiveEntry(path: Array("m".utf8), kind: .symlink), .symlink("n", to: ""),
            .symlink("../o", to: "a"), .symlink("p", to: "a\0b"),
        ])
        #expect(found.links.isEmpty && found.skipped == SkippedItems([.link: 4, .unsafeName: 1]))
    }

    /// A link never takes a name from a file, whichever comes first, nor gets another one itself.
    @Test(arguments: ["in", "IN", "\u{200B}in"]) func aNameBelongsToTheFile(name: String) throws {
        let found = try finish([
            .file("d/a"), .symlink("in", to: "d"), .file("\(name)/b"), .symlink("f", to: "d/a"), .file("f"),
            .symlink("f/x", to: "../d"), .symlink("l", to: "d/a"), .symlink("L", to: "d"),
        ])
        #expect(found.links == ["f 2/x -> ../d", "l -> d/a"] && found.numbers == [2, 3])
        #expect(found.skipped == SkippedItems([.link: 3, .renamed: 1]), "The folder f is a twin, as for a file in it.")
    }

    /// The disk refused a file, or the password did not open it: nothing may lead to it.
    @Test func aLinkToAFileThatWasNotWrittenIsLeftOut() throws {
        let found = try finish([.file("a"), .symlink("l", to: "a"), .file("b")], without: ["a"])
        #expect(found.links.isEmpty && found.skipped == SkippedItems([.link: 1]))
    }

    /// An extraction with one item publishes that item and nothing around it; a new archive holds everything.
    @Test func aLinkMustStayInTheOneItemThatIsPublished() throws {
        let entries: [ArchiveEntry] = [
            .file("T/a"), .symlink("T/in", to: "a"), .symlink("T/out", to: "../T/a"),
            .symlink("Apps", to: "/Applications"),
        ]
        #expect(try finish(entries, isPublished: true).links == ["T/in -> a"])
        #expect(try finish(entries).links == ["T/in -> a", "T/out -> ../T/a"])
        #expect(try finish(entries + [.file("b")], isPublished: true).links == ["T/in -> a", "T/out -> ../T/a"])
    }

    /// On a FAT the first link would be the folder "x:", and the second lead out of the tree from there.
    @Test func noNewArchiveHasALinkThatLeavesItOnAFAT() throws {
        let standIn = "x\u{F022}"
        let found = try finish([
            .file("App/x:/keep"), .file("App/marker"), .file("App/d1/d2/d3/f"),
            .symlink("App/\(standIn)", to: "d1/d2/d3"),
            .symlink("App/innocent.txt", to: "\(standIn)/../../../marker"), .symlink("App/ok", to: "marker"),
        ])
        #expect(found.links == ["App/ok -> marker"] && found.skipped == SkippedItems([.link: 2]))
    }

    /// On exFAT the name is `._f`, where macOS keeps what it knows of `f`, such as where it came from.
    @Test func aStandInForADotHidesNoMetadata() throws {
        let found = try finish([.file("f"), .file("\u{F029}_f"), .file("d/.\u{F029}"), .file("\u{F029}a")])
        #expect(found.skipped == SkippedItems([.metadata: 1, .unsafeName: 1]))
        #expect(ExtractLayout.soleItem(among: ["\u{F029}zshenv"]) == nil)
    }

    /// On exFAT and FAT these would be a second "." or "..", which no listing shows, or a name that is not found again.
    @Test(arguments: [
        "\u{F029}", "\u{F029}\u{F029}", ".\u{F029}", "\u{F029}.", "\u{F029}.NamedFork", "..named\u{F000}fork",
        "\u{F000}",
        "a\u{F02A}",
    ])
    func aNameThatSuchADriveLosesIsLeftOut(name: String) throws {
        let found = try finish([
            .file("T/\(name)/a"), .file("T/\(name)"), .file("T/b"), .hardlink("h", to: "T/\(name)"),
        ])
        #expect(found.skipped == SkippedItems([.unsafeName: 2, .link: 1]))
    }

    @Test func aHardlinkToALinkIsLeftOut() throws {
        let found = try finish([.file("b"), .symlink("a", to: "b"), .hardlink("h", to: "a")])
        #expect(found.links == ["a -> b"] && found.skipped == SkippedItems([.link: 1]))
    }

    @Test func linksCountAsItems() throws {
        var policy = ArchiveEntryPolicy(root: .sampleRoot, maxItems: 2)
        guard case .write(let file) = try policy.decide(.file("a")) else { return #expect(Bool(false)) }
        for name in ["l", "m"] { #expect(try policy.decide(.symlink(name, to: "a")) == .link) }
        #expect(throws: JobError.unsupportedInput(.tooManyEntries)) {
            try policy.finishLinks(among: [file])
        }
    }

    /// The path limit holds for links too.
    @Test func aLinkWithTooLongAPathIsLeftOut() throws {
        let room = 1_023 - URL.sampleRoot.path.utf8.count - 1
        let folders = String(repeating: String(repeating: "d", count: 99) + "/", count: room / 100)
        let found = try finish([
            .file("a"), .symlink(folders + String(repeating: "l", count: room - folders.utf8.count + 1), to: "."),
        ])
        #expect(found.links.isEmpty && found.skipped == SkippedItems([.longName: 1]))
    }
}
