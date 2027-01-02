import EngineTestSupport
import Foundation
import PDFKit
import Synchronization
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import EnginePDF

/// Split: each part in a file of its own in the staged folder, with the input's encryption.
@Suite("Split writes each part into the staged folder")
struct SplitTests {
    private let user = randomPassword("user")
    private let owner = randomPassword("owner")

    private func secret(_ text: String) -> JobSecret { JobSecret(utf8: text) }

    private func items(_ output: StagedOutput) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: output.url.path).sorted()
    }

    private func pageCounts(_ output: StagedOutput) throws -> [Int] {
        try items(output).map { PDFDocument(url: output.url.appending(path: $0))?.pageCount ?? 0 }
    }

    private func text(_ output: StagedOutput, _ name: String, page: Int = 0) -> String {
        PDFDocument(url: output.url.appending(path: name))?.page(at: page)?.string ?? ""
    }

    @Test func sixtyThreePagesEveryFour() async throws {
        let rig = try PDFToolRig()
        let source = try PDFFixtures.plain(in: rig.dir.url, name: "Report.pdf", pages: 63)

        let (output, plan) = try await rig.run(.split(.every(4)), source)

        #expect(output.url == rig.workspace.stagedFolder && output.itemCount == 16 && plan.notes.isEmpty)
        #expect(try items(output) == (1...16).map { String(format: "Report %03d.pdf", $0) })
        #expect(try pageCounts(output) == Array(repeating: 4, count: 15) + [3])
        let sizes = try items(output).map { PDFEngine.size(of: output.url.appending(path: $0)) }
        #expect(output.byteCount == sizes.reduce(0, +))
        #expect(text(output, "Report 016.pdf", page: 2).contains("page 63 of 63"))
        #expect(try JSONDecoder().decode(ExecutionPlan.self, from: JSONEncoder().encode(plan)) == plan)
    }

    @Test(arguments: [
        (SplitMode.everyPage, 5, ["X 001.pdf", "X 002.pdf", "X 003.pdf", "X 004.pdf", "X 005.pdf"], [1, 1, 1, 1, 1]),
        (.ranges("1-3, 7, 10-end"), 12, ["X 001.pdf", "X 002.pdf", "X 003.pdf"], [3, 1, 3]),
        (.oddEven, 5, ["X Even.pdf", "X Odd.pdf"], [2, 3]),
    ])
    func eachModeMakesItsParts(mode: SplitMode, pages: Int, names: [String], counts: [Int]) async throws {
        let rig = try PDFToolRig()
        let source = try PDFFixtures.plain(in: rig.dir.url, name: "X.pdf", pages: pages)
        let output = try await rig.run(.split(mode), source).output
        #expect(try items(output) == names && pageCounts(output) == counts)
    }

    @Test func aBackwardsRangeRunsBackwards() async throws {
        let rig = try PDFToolRig()
        let source = try PDFFixtures.plain(in: rig.dir.url, name: "X.pdf", pages: 12)
        let output = try await rig.run(.split(.ranges("12-3")), source).output
        #expect(text(output, "X 001.pdf").contains("page 12 of 12"))
        #expect(text(output, "X 001.pdf", page: 9).contains("page 3 of 12"))
    }

    @Test func partsOfARestrictedFileKeepItsLockAndRestrictions() async throws {
        let rig = try PDFToolRig()
        let source = try r6File(
            in: rig.dir.url, name: "X.pdf", user: user, owner: owner, permissions: R6Permissions(assemble: false))
        let original = try PDFInspector.inspect(source, password: secret(user))

        let (output, plan) = try await rig.run(.split(.everyPage), source, JobSecrets(input: secret(owner)))

        for name in try items(output) {
            let facts = try PDFInspector.inspect(output.url.appending(path: name), password: secret(user))
            #expect(facts.encryption == original.encryption && facts.permissions == original.permissions)
            #expect(facts.matched == .user && facts.pageCount == 1)
        }
        let encoded = try JSONEncoder().encode(plan)
        #expect(!holds(encoded, user) && !holds(encoded, owner))
    }

    @Test(arguments: [40, 128])
    func partsOfALockedFileKeepItsOldCipher(keyLength: Int) async throws {
        let rig = try PDFToolRig()
        let source = try PDFFixtures.encrypted(in: rig.dir.url, keyLength: keyLength, user: user, owner: owner)
        let original = try PDFInspector.inspect(source, password: secret(user))
        let output = try await rig.run(.split(.everyPage), source, JobSecrets(input: secret(user))).output
        let facts = try PDFInspector.inspect(output.url.appending(path: "locked 002.pdf"), password: secret(user))
        #expect(facts.encryption == original.encryption && !facts.opensWithoutPassword)
    }

    /// Execute and verify find the form that opens the file as prepare did.
    @Test func aPasswordInAnotherUnicodeFormWorksInEveryStep() async throws {
        let rig = try PDFToolRig()
        let source = try r6File(in: rig.dir.url, user: "caf\u{E9}-\(user)")
        let secrets = JobSecrets(input: secret("cafe\u{301}-\(user)"))
        #expect(try await rig.refusal(.split(.everyPage), source, secrets) == nil)
    }

    @Test func aFileThatMayNotBeTakenApartNeedsItsOwnerPassword() async throws {
        let rig = try PDFToolRig()
        let source = try r6File(
            in: rig.dir.url, user: user, owner: owner, permissions: R6Permissions(assemble: false))
        let refused = try await rig.refusal(.split(.everyPage), source, JobSecrets(input: secret(user)))
        #expect(refused == .permissionNeeded(.assemble, input: 0))
        #expect(try await rig.refusal(.split(.everyPage), source) == .passwordRequired)
        #expect(
            try await rig.refusal(.split(.everyPage), source, JobSecrets(input: secret("not " + user)))
                == .wrongPassword)
        #expect(try rig.leftovers().isEmpty)
    }

    @Test(arguments: [
        (SplitMode.everyPage, 1, InputRejection.singlePage), (.ranges("1-9"), 3, .badPageRange),
        (.every(3), 3, .badPageRange),
        (.ranges(Array(repeating: "1-end", count: 21).joined(separator: ",")), 1_000, .tooManyPages),
    ])
    func aSplitThatDoesNotFitIsRefused(mode: SplitMode, pages: Int, reason: InputRejection) async throws {
        let rig = try PDFToolRig()
        let source = try PDFFixtures.manyPages(in: rig.dir.url, name: "X.pdf", pages: pages)
        #expect(try await rig.refusal(.split(mode), source) == .unsupportedInput(reason))
        #expect(try rig.leftovers().isEmpty)
    }

    /// Every range is a copy of its pages, so the parts together can be far bigger than the input.
    @Test func theByteLimitCountsAllPartsTogether() async throws {
        let rig = try PDFToolRig()
        let source = try PDFFixtures.photo(in: rig.dir.url)
        let twoPages = rig.dir.url.appending(path: "X.pdf")
        try QPDFPagesBridge.merge([.init(url: source, password: nil), .init(url: source, password: nil)], to: twoPages)
        let whole = PDFEngine.size(of: twoPages)
        let mode = PDFToolSpec.split(.ranges(Array(repeating: "1-2", count: 50).joined(separator: ",")))
        let written = Mutex(0)
        let sink = ProgressSink(interval: .zero) { _ in written.withLock { $0 += 1 } }

        let refused = try await rig.refusal(
            mode, twoPages, context: ExecutionContext(progress: sink, outputByteLimit: whole * 5))

        #expect(refused == .diskFull)
        #expect(written.withLock { $0 } < 8)
        #expect(try rig.leftovers().isEmpty)
    }

    @Test func progressCountsTheParts() async throws {
        let rig = try PDFToolRig()
        let source = try PDFFixtures.plain(in: rig.dir.url, pages: 4)
        let seen = Mutex<[Double]>([])
        let sink = ProgressSink(interval: .zero) { progress in
            if let fraction = progress.fraction { seen.withLock { $0.append(fraction) } }
        }
        _ = try await rig.run(.split(.everyPage), source, context: ExecutionContext(progress: sink))
        #expect(seen.withLock { $0 } == [0.25, 0.5, 0.75, 1])
    }

    @Test func aCancelBetweenTwoPartsLeavesNone() async throws {
        let rig = try PDFToolRig()
        let source = try PDFFixtures.plain(in: rig.dir.url, pages: 40)
        let plan = try await rig.prepare(.split(.everyPage), source)
        let running = Mutex<Task<JobError?, Never>?>(nil)
        let seen = Mutex(0)
        let sink = ProgressSink(interval: .zero) { _ in
            seen.withLock { $0 += 1 }
            running.withLock { $0?.cancel() }
        }
        let started = AsyncStream<Void>.makeStream()
        let task = Task<JobError?, Never> {
            for await _ in started.stream { break }
            do throws(JobError) {
                _ = try await rig.engine.execute(plan, context: ExecutionContext(progress: sink))
                return nil
            } catch {
                return error
            }
        }
        running.withLock { $0 = task }
        started.continuation.yield()

        #expect(await task.value == .cancelled)
        #expect(seen.withLock { $0 } == 1)
        #expect(try rig.leftovers().isEmpty)
    }

    @Test(arguments: ["missing", "extra", "other pages", "unlocked"])
    func verifyLooksAtEveryPart(change: String) async throws {
        let rig = try PDFToolRig()
        let source = try r6File(in: rig.dir.url, name: "X.pdf", user: user)
        let secrets = JobSecrets(input: secret(user))
        let (output, plan) = try await rig.run(.split(.everyPage), source, secrets)
        let last = output.url.appending(path: "X 002.pdf")
        if change != "extra" { try FileManager.default.removeItem(at: last) }
        switch change {
        case "missing": break
        case "extra": try Data("x".utf8).write(to: output.url.appending(path: "X 003.pdf"))
        case "unlocked": _ = try PDFFixtures.plain(in: output.url, name: "X 002.pdf", pages: 1)
        default:
            try QPDFPagesBridge.optimise(.init(url: source, password: secret(user)), mode: .keepStreams, to: last)
        }
        var failed: (any Error)?
        do { try await rig.engine.verify(output, plan: plan, secrets: secrets) } catch { failed = error }
        guard case .verificationFailed = failed as? JobError else {
            Issue.record("passed or failed otherwise: \(String(describing: failed))")
            return
        }
    }

    @Test(arguments: [false, true])
    func partsKeepTheTitleAndTheAuthor(locked: Bool) async throws {
        let rig = try PDFToolRig()
        let (title, author) = ("Plan f\u{FC}r 2027 \u{1F4C4}", "Zivlet Test")
        let source = try PDFFixtures.titled(
            in: rig.dir.url, name: "X.pdf", title: title, author: author, user: locked ? user : nil)
        let output = try await rig.run(.split(.everyPage), source, JobSecrets(input: locked ? secret(user) : nil))
            .output
        for name in try items(output) {
            let part = try #require(PDFDocument(url: output.url.appending(path: name)))
            if locked { #expect(part.unlock(withPassword: user)) }
            #expect(part.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String == title)
            #expect(part.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String == author)
        }
    }

    /// One part alone may be more than fits; it is stopped while it is written.
    @Test func aPartThatOutgrowsTheFreeSpaceStopsTheSplit() async throws {
        let rig = try PDFToolRig()
        let source = try PDFFixtures.plain(in: rig.dir.url, pages: 3)
        let output = rig.dir.url.appending(path: "part.pdf")
        let limits = QPDFLimits(maxOutputBytes: 100)

        #expect(throws: PDFEngineError.outputTooLarge) {
            try QPDFPagesBridge.split(
                .init(url: source, password: nil), limits: limits, into: [.init(pages: [1], output: output)])
        }

        #expect(!FileManager.default.fileExists(atPath: output.path))
    }

    /// A part takes its form over as it is: a field that shows on several of its pages stays one field.
    @Test func aPartOfAFormKeepsItsFieldsNamesAndValues() async throws {
        let rig = try PDFToolRig()
        let source = try PDFFixtures.formTree(in: rig.dir.url, pages: 80, fields: 2)
        let output = try await rig.run(.split(.ranges("1-80")), source).output

        let name = try #require(try FileManager.default.contentsOfDirectory(atPath: output.url.path).first)
        let part = output.url.appending(path: name)
        #expect(try Self.fields(part) == Self.fields(source))
        let (before, after) = (
            try PDFInspector.inspect(source, password: nil), try PDFInspector.inspect(part, password: nil)
        )
        #expect(after.fieldCount == before.fieldCount && after.fieldsOnPages == before.fieldsOnPages)
        #expect(output.byteCount < 2 * PDFEngine.size(of: source))
    }

    private static func fields(_ url: URL) throws -> [[String?]] {
        let document = try #require(PDFDocument(url: url))
        return (0..<document.pageCount).compactMap { document.page(at: $0) }.flatMap(\.annotations)
            .map { [$0.fieldName, $0.widgetStringValue] }
    }
}
