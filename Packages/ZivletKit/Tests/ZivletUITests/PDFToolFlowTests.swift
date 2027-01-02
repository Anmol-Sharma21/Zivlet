import Foundation
import Testing
import ZivletActions
import ZivletCore
import ZivletRuntime

@testable import ZivletUI

/// Merge, Split and Compress of files that may be locked.
@Suite("Locked PDFs in the PDF tools")
@MainActor
struct PDFToolFlowTests {
    private static let locked = ProtectInspection.locked(restrictionsOnly: false)
    private static let restricted = ProtectInspection.locked(restrictionsOnly: true)
    private static let mergeReason =
        "This PDF doesn't allow its pages to be combined. Enter its owner password to merge it."
    private static let splitReason =
        "This PDF doesn't allow its pages to be taken apart. Enter its owner password to split it."
    /// Any end that is not about a password is the job's own.
    private static let done = JobState.cancelled

    private struct Job: Sendable {
        let files: [String]
        let spec: PDFToolSpec
        /// The typed text by input: the first file's is 0, as in the job's errors.
        let typed: [Int: String]
        let secrets: [JobSecret]
    }

    /// Ends each job with the next of `ends`, then `done`, and wipes its secrets as the service does.
    private final class Jobs {
        var ends: [JobState]
        var all: [Job] = []
        init(_ ends: [JobState] = []) { self.ends = ends }

        func submit(_ files: [URL], _ spec: PDFToolSpec, _ secrets: [URL: JobSecrets]) -> [URL: JobState] {
            let held = files.first.flatMap { secrets[$0] }
            var typed = (held?.others ?? [:]).reduce(into: [Int: String]()) { $0[$1.key + 1] = Self.text($1.value) }
            typed[0] = held?.input.map(Self.text)
            let kept = secrets.values.flatMap(\.all)
            all.append(Job(files: files.map(\.lastPathComponent), spec: spec, typed: typed, secrets: kept))
            kept.forEach { $0.wipe() }
            let end = held == nil && files.count > 1 && !spec.isMerge ? done : ends.isEmpty ? done : ends.removeFirst()
            return Dictionary(uniqueKeysWithValues: files.map { ($0, end) })
        }

        private static func text(_ secret: JobSecret) -> String {
            secret.withBytes { String(decoding: $0, as: UTF8.self) }
        }
    }

    private let files = ["a.pdf", "b.pdf", "c.pdf"].map { URL(fileURLWithPath: "/in/" + $0) }

    private func answer(_ text: String, owner: Bool = false) -> PasswordAnswer {
        let secret = JobSecret(utf8: text)
        return .secrets(owner ? JobSecrets(owner: secret) : JobSecrets(input: secret), sameForAll: false)
    }

    private func flow(
        _ found: [ProtectInspection], _ prompter: ProtectBatchTests.FakePrompter, _ jobs: Jobs
    ) -> PDFToolFlow {
        PDFToolFlow(inspect: { _ in found }, prompter: prompter) { jobs.submit($0, $1, $2) }
    }

    // MARK: Split and Compress

    @Test(arguments: [PDFToolSpec.split(.everyPage), .compress(.balanced)])
    func openFilesGoInOneBatchAndALockedOneAfterItsPassword(spec: PDFToolSpec) async {
        let (prompter, jobs) = (ProtectBatchTests.FakePrompter([answer("right")]), Jobs())
        let outcome = await flow([.plain, Self.locked, .plain], prompter, jobs).run(spec, on: files, near: nil)
        #expect(jobs.all.map(\.files).sorted { $0.count > $1.count } == [["a.pdf", "c.pdf"], ["b.pdf"]])
        #expect(jobs.all.allSatisfy { $0.spec == spec })
        #expect(jobs.all.first { $0.files == ["b.pdf"] }?.typed == [0: "right"])
        #expect(prompter.asked.map(\.files) == [["b.pdf"]] && outcome.notice == nil)
    }

    @Test func aSplitThatNeedsTheOwnerPasswordAsksForItWithTheReason() async {
        let prompter = ProtectBatchTests.FakePrompter([
            answer("user"), answer("wrong", owner: true), answer("owner", owner: true),
        ])
        let jobs = Jobs([.failed(.permissionNeeded(.assemble, input: 0)), .failed(.wrongPassword)])
        _ = await flow([Self.locked], prompter, jobs).run(.split(.everyPage), on: [files[0]], near: nil)
        #expect(prompter.asked.map(\.mode) == [.open, .ownerNeeded, .ownerNeeded])
        #expect(prompter.asked.map(\.reason) == [nil, Self.splitReason, Self.splitReason])
        #expect(prompter.retried == [["a.pdf"]], "only the second owner password was a wrong one")
        #expect(jobs.all.map(\.typed) == [[0: "user"], [0: "wrong"], [0: "owner"]])
    }

    /// A file with restrictions only opens without a password, and many of them allow what the tool does.
    @Test func aRestrictedFileIsAskedForOnlyWhenTheJobRefuses() async {
        let refused = JobState.failed(.permissionNeeded(.assemble, input: 0))
        let prompter = ProtectBatchTests.FakePrompter([answer("owner", owner: true)])
        let jobs = Jobs([refused, Self.done, Self.done])
        _ = await flow([Self.restricted, Self.restricted], prompter, jobs)
            .run(.split(.everyPage), on: Array(files.prefix(2)), near: nil)
        #expect(jobs.all.map(\.files) == [["a.pdf"], ["a.pdf"], ["b.pdf"]])
        #expect(jobs.all.map(\.typed) == [[:], [0: "owner"], [:]])
        #expect(prompter.asked.map(\.files) == [["a.pdf"]] && prompter.asked.map(\.mode) == [.ownerNeeded])
    }

    /// Compress changes nothing a restriction forbids.
    @Test func compressTakesRestrictedFilesWithTheOpenOnes() async {
        let (prompter, jobs) = (ProtectBatchTests.FakePrompter([]), Jobs())
        _ = await flow([.plain, Self.restricted], prompter, jobs)
            .run(.compress(.lossless), on: Array(files.prefix(2)), near: nil)
        #expect(jobs.all.map(\.files) == [["a.pdf", "b.pdf"]] && prompter.asked.isEmpty)
    }

    @Test func cancelSkipsThatFileAndSaysSo() async {
        let (prompter, jobs) = (ProtectBatchTests.FakePrompter([.cancelled]), Jobs())
        let outcome = await flow([.plain, Self.locked, .plain], prompter, jobs)
            .run(.split(.everyPage), on: files, near: nil)
        #expect(jobs.all.map(\.files) == [["a.pdf", "c.pdf"]])
        #expect(outcome.notice == .failed(ActionCard(title: "Needs a password", lines: ["b.pdf"])))
    }

    // MARK: Merge

    private func merge(
        _ found: [ProtectInspection], _ prompter: ProtectBatchTests.FakePrompter, _ jobs: Jobs
    ) async -> LockedConversionFlow.Outcome {
        await flow(found, prompter, jobs).run(.merge(others: []), on: files, near: nil)
    }

    @Test func aMergeAsksForEachLockedFileInOrderAndRunsOnce() async {
        let (prompter, jobs) = (ProtectBatchTests.FakePrompter([answer("b"), answer("c")]), Jobs())
        let outcome = await merge([.plain, Self.locked, Self.locked], prompter, jobs)
        #expect(prompter.asked.map(\.files) == [["b.pdf"], ["c.pdf"]] && prompter.retried.isEmpty)
        #expect(jobs.all.map(\.files) == [["a.pdf", "b.pdf", "c.pdf"]])
        #expect(jobs.all.map(\.typed) == [[1: "b", 2: "c"]] && outcome.notice == nil)
    }

    @Test func aWrongPasswordAsksForThatFileOnlyAndKeepsTheOthers() async {
        let prompter = ProtectBatchTests.FakePrompter([answer("a"), answer("b"), answer("bad"), answer("c")])
        let jobs = Jobs([.failed(.wrongPasswordForInput(2))])
        _ = await merge([Self.locked, Self.locked, Self.locked], prompter, jobs)
        #expect(prompter.retried == [["c.pdf"]])
        #expect(jobs.all.map(\.typed) == [[0: "a", 1: "b", 2: "bad"], [0: "a", 1: "b", 2: "c"]])
        #expect(jobs.all.flatMap(\.secrets).allSatisfy { $0.isWiped })
    }

    @Test func aMergeThatNeedsAnOwnerPasswordAsksForItWithTheReason() async {
        let prompter = ProtectBatchTests.FakePrompter([answer("bad", owner: true), answer("owner", owner: true)])
        let jobs = Jobs([
            .failed(.permissionNeeded(.allPermissions, input: 1)), .failed(.wrongPasswordForInput(1)),
        ])
        _ = await merge([.plain, Self.restricted, .plain], prompter, jobs)
        #expect(prompter.asked.map(\.files) == [["b.pdf"], ["b.pdf"]])
        #expect(prompter.asked.allSatisfy { $0.mode == .ownerNeeded && $0.reason == Self.mergeReason })
        #expect(prompter.retried == [["b.pdf"]])
        #expect(jobs.all.map(\.typed) == [[:], [1: "bad"], [1: "owner"]])
    }

    /// Without one of its files it would not be the merge that was asked for.
    @Test(arguments: [PasswordAnswer.cancelled, .unavailable])
    func cancelRunsNoMergeAndEveryPasswordIsWiped(end: PasswordAnswer) async {
        let typed = JobSecret(utf8: "b")
        let prompter = ProtectBatchTests.FakePrompter([
            .secrets(JobSecrets(input: typed), sameForAll: false), end,
        ])
        let jobs = Jobs()
        let outcome = await merge([.plain, Self.locked, Self.locked], prompter, jobs)
        #expect(jobs.all.isEmpty && typed.isWiped)
        #expect(outcome.skipped == [files[2]] && outcome.unavailable == (end == .unavailable))
    }

    @Test func theTypedPasswordsAreWipedWhenTheMergeEnds() async {
        let secrets = ["b", "bad", "c"].map { JobSecret(utf8: $0) }
        let prompter = ProtectBatchTests.FakePrompter(
            secrets.map { .secrets(JobSecrets(input: $0), sameForAll: false) })
        _ = await merge(
            [.plain, Self.locked, Self.locked], prompter, Jobs([.failed(.wrongPasswordForInput(2))]))
        #expect(secrets.allSatisfy { $0.isWiped })
    }

    /// A file that is not what it seemed, or a full disk, is the job's own end.
    @Test func anotherErrorEndsTheMerge() async {
        let (prompter, jobs) = (ProtectBatchTests.FakePrompter([]), Jobs([.failed(.diskFull)]))
        let outcome = await merge([.plain, .plain, .plain], prompter, jobs)
        #expect(jobs.all.count == 1 && prompter.asked.isEmpty && outcome.notice == nil)
    }
}
