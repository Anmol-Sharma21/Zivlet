import Darwin
import EngineTestSupport
import Foundation
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import EnginePDF

/// A name is looked up as the kind of resource its operator uses; a part keeps what it names, and says so when nobody
/// can tell whether it names anything.
@Suite("A part keeps a resource by the operator that uses it")
struct SplitNamesTests {
    private static let pairs = PDFFixtures.ResourceKind.allCases.flatMap { first in
        PDFFixtures.ResourceKind.allCases.filter { $0 != first }.map { (first, $0) }
    }

    /// Splits `source` in two and checks that each part shows its page as the whole does.
    private func split(_ source: URL, in rig: PDFToolRig) async throws -> (parts: [Data], notes: [PlanNote]) {
        let output = try await rig.run(.split(.everyPage), source).output
        let parts = (1...2).map { output.url.appending(path: "X 00\($0).pdf") }
        for (index, part) in parts.enumerated() {
            let before = try pixels(source, page: index)
            #expect(try pixels(part, page: 0) == before)
            #expect(Set(before).count > 1)
        }
        return (try parts.map { try Data(contentsOf: $0) }, output.foundNotes)
    }

    private func expectOnlyItsOwn(_ split: (parts: [Data], notes: [PlanNote])) {
        #expect(split.notes.isEmpty)
        for (index, part) in split.parts.enumerated() {
            #expect(holds(part, PDFFixtures.mark(page: index + 1)))
            #expect(!holds(part, PDFFixtures.mark(page: 2 - index)))
        }
    }

    @Test(arguments: pairs)
    func aNameOfOneKindKeepsNoOther(_ first: PDFFixtures.ResourceKind, _ second: PDFFixtures.ResourceKind) async throws
    {
        let rig = try PDFToolRig()
        expectOnlyItsOwn(try await split(try PDFFixtures.oneName(first, second, in: rig.dir.url), in: rig))
    }

    @Test(arguments: PDFFixtures.Mention.allCases)
    func aNameThatNamesNothingKeepsNothing(_ mention: PDFFixtures.Mention) async throws {
        let rig = try PDFToolRig()
        expectOnlyItsOwn(try await split(try PDFFixtures.mentioning(mention, in: rig.dir.url), in: rig))
    }

    @Test(arguments: PDFFixtures.Doubt.allCases)
    func aNameNobodyCanPlaceIsKeptAndToldOf(_ doubt: PDFFixtures.Doubt) async throws {
        let rig = try PDFToolRig()
        let (parts, notes) = try await split(try PDFFixtures.doubting(doubt, in: rig.dir.url), in: rig)
        #expect(holds(parts[0], PDFFixtures.mark(page: 1)) && holds(parts[0], PDFFixtures.mark(page: 2)))
        #expect(holds(parts[1], PDFFixtures.mark(page: 2)) && !holds(parts[1], PDFFixtures.mark(page: 1)))
        #expect(notes == [.partsHoldMore(parts: [1], count: 1)])
    }

    @Test func contentOfAlmostTheMostReadInMemoryIsStillFollowed() async throws {
        let rig = try PDFToolRig()
        expectOnlyItsOwn(try await split(try PDFFixtures.bulky(.underTheLimit, in: rig.dir.url), in: rig))
    }

    /// Reading goes on without holding it all, and what it can't place is kept.
    @Test(arguments: [PDFFixtures.Bulk.overTheLimit, .operands, .names])
    func contentThatIsTooMuchKeepsWhatItMayUse(_ bulk: PDFFixtures.Bulk) async throws {
        let rig = try PDFToolRig()
        let (parts, notes) = try await split(try PDFFixtures.bulky(bulk, in: rig.dir.url), in: rig)
        #expect(holds(parts[0], PDFFixtures.mark(page: 1)) && holds(parts[0], PDFFixtures.mark(page: 2)))
        #expect(!holds(parts[1], PDFFixtures.mark(page: 1)))
        #expect(notes == [.partsHoldMore(parts: [1], count: 1)])
    }

    /// Every form needs what the forms in it don't find, so names add up with the depth. The thread's own time is
    /// counted, so other tests don't matter. Before there was a bound, 600 forms took 22 s and 300 took 3 s.
    @Test(arguments: [(600, false), (2_500, true)])
    func nestedFormsAreFollowedUpToAPoint(_ count: Int, _ isTooMuch: Bool) throws {
        let dir = try TempDir(prefix: "zivlet-nested")
        let source = try PDFFixtures.nested(count, in: dir.url)
        let parts = (1...2).map { QPDFPagesBridge.Part(pages: [$0], output: dir.url.appending(path: "\($0).pdf")) }
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)

        let holdingMore = try QPDFPagesBridge.split(.init(url: source, password: nil), into: parts)

        #expect(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start < 20_000_000_000)
        #expect(holdingMore == (isTooMuch ? [1] : []))
        let written = try parts.map { try Data(contentsOf: $0.output) }
        #expect(written.map(\.count).max() ?? 0 < 2 * Int(PDFEngine.size(of: source)))
        #expect(holds(written[0], PDFFixtures.mark(page: 1)))
        #expect(holds(written[0], PDFFixtures.mark(page: 2)) == isTooMuch)
        #expect(holds(written[1], PDFFixtures.mark(page: 2)) && !holds(written[1], PDFFixtures.mark(page: 1)))
    }

    @Test func aPictureInTheContentKeepsItsColours() async throws {
        let rig = try PDFToolRig()
        expectOnlyItsOwn(try await split(try PDFFixtures.inlinePicture(in: rig.dir.url), in: rig))
    }

    @Test func contentCutBetweenANameAndItsOperatorIsOneContent() async throws {
        let rig = try PDFToolRig()
        expectOnlyItsOwn(try await split(try PDFFixtures.cutContent(in: rig.dir.url), in: rig))
    }
}
