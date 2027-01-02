import CoreGraphics
import EngineTestSupport
import EngineVision
import Foundation
import Synchronization
import TestSupport
import Testing
import ZivletCore
import ZivletEngineKit

@testable import EnginePDF

/// PDF to TXT and MD: the text layer, and recognition where a page has none.
@Suite("PDF pages become text")
struct TextConversionTests {
    private let user = randomPassword("user")
    private let owner = randomPassword("owner")
    private let lines = (1...3).map { "This is the long line of page \($0)" }

    /// Answers each page it is shown with the next text, and may act before it does.
    final class Reader: TextRecognizing {
        private let answers: [Result<String, TextError>]
        private let before: @Sendable (Int) -> Void
        let seen = Mutex<[[LanguageTag]]>([])

        init(_ answers: [Result<String, TextError>], before: @escaping @Sendable (Int) -> Void = { _ in }) {
            self.answers = answers
            self.before = before
        }

        var calls: Int { seen.withLock { $0.count } }

        func recognize(_ image: CGImage, languages: [LanguageTag]) async throws(TextError) -> RecognizedPage {
            let call = seen.withLock { seen in
                seen.append(languages)
                return seen.count
            }
            before(call)
            if Task.isCancelled { throw .cancelled }
            return RecognizedPage(text: try answers[min(call, answers.count) - 1].get())
        }
    }

    private func rig(_ target: FormatID, _ reader: Reader = Reader([.success("")])) throws -> PDFToolRig {
        try PDFToolRig(engine: PDFEngine(recognizer: reader), target: target)
    }

    @Test(arguments: [(FormatID.txt, "\n\n"), (.md, "\n\n---\n\n")])
    func theTextLayerIsWrittenInOrder(target: FormatID, separator: String) async throws {
        let reader = Reader([.success("recognised")])
        let rig = try rig(target, reader)
        let source = try PDFFixtures.lines(in: rig.dir.url, lines)
        let seen = Mutex<[Double]>([])
        let sink = ProgressSink(interval: .zero) { progress in
            if let fraction = progress.fraction { seen.withLock { $0.append(fraction) } }
        }

        let (output, plan) = try await rig.run(.convert(target), source, context: ExecutionContext(progress: sink))

        #expect(output.url == rig.workspace.stagedFile && output.itemCount == nil && output.format == target)
        let text = try String(contentsOf: output.url, encoding: .utf8)
        #expect(text == lines.joined(separator: separator) + "\n")
        #expect(output.byteCount == Int64(text.utf8.count) && plan.notes.isEmpty && reader.calls == 0)
        #expect(seen.withLock { $0 }.last == 1 && seen.withLock { $0.count } == 3)
        #expect(try JSONDecoder().decode(ExecutionPlan.self, from: JSONEncoder().encode(plan)) == plan)
    }

    /// A page without text is a picture of text, and is read.
    @Test func aPageWithoutALayerIsRecognisedInItsPlace() async throws {
        let reader = Reader([.success("# seen \r\n")])
        let rig = try rig(.md, reader)
        let source = try PDFFixtures.lines(in: rig.dir.url, [lines[0], "", lines[2]])
        let output = try await rig.run(.convert(.md), source, languages: ["hi-Deva", "en-Latn"]).output
        let text = try String(contentsOf: output.url, encoding: .utf8)
        #expect(text == "\(lines[0])\n\n---\n\n\\# seen\n\n---\n\n\(lines[2])\n")
        #expect(reader.seen.withLock { $0 } == [[.hindi, .english]])
    }

    @Test func aRequestWithoutLanguagesIsReadAsEnglish() async throws {
        let reader = Reader([.success("seen")])
        let rig = try rig(.txt, reader)
        _ = try await rig.run(.convert(.txt), try PDFFixtures.lines(in: rig.dir.url, [""]))
        #expect(reader.seen.withLock { $0 } == [[.english]])
    }

    @Test(arguments: [FormatID.txt, .md])
    func aFileWithoutTextWritesNothing(target: FormatID) async throws {
        let rig = try rig(target)
        let source = try PDFFixtures.lines(in: rig.dir.url, ["", ""])
        #expect(try await rig.refusal(.convert(target), source) == .noTextFound)
        #expect(try rig.leftovers().isEmpty)
    }

    @Test(arguments: [
        (TextError.unavailable, JobError.recognitionUnavailable), (.recognitionFailed("x"), .recognitionFailed),
        (.cancelled, .cancelled),
    ])
    func aFailedRecognitionWritesNothing(error: TextError, expected: JobError) async throws {
        let rig = try rig(.txt, Reader([.success("seen"), .failure(error)]))
        let source = try PDFFixtures.lines(in: rig.dir.url, ["", ""])
        #expect(try await rig.refusal(.convert(.txt), source) == expected)
        #expect(try rig.leftovers().isEmpty)
    }

    @Test func aCancelWhileAPageIsReadStopsThere() async throws {
        let running = Mutex<Task<JobError?, Never>?>(nil)
        let reader = Reader([.success("seen")]) { call in
            if call == 2 { running.withLock { $0?.cancel() } }
        }
        let rig = try rig(.txt, reader)
        let plan = try await rig.prepare(
            .convert(.txt), try PDFFixtures.lines(in: rig.dir.url, Array(repeating: "", count: 5)))
        let started = AsyncStream<Void>.makeStream()
        let task = Task<JobError?, Never> {
            for await _ in started.stream { break }
            do throws(JobError) {
                _ = try await rig.engine.execute(plan, context: ExecutionContext())
                return nil
            } catch {
                return error
            }
        }
        running.withLock { $0 = task }
        started.continuation.yield()

        #expect(await task.value == .cancelled && reader.calls == 2)
        #expect(try rig.leftovers().isEmpty)
    }

    @Test func aFullDiskLeavesNothing() async throws {
        let rig = try rig(.txt)
        let source = try PDFFixtures.lines(in: rig.dir.url, lines)
        let refused = try await rig.refusal(.convert(.txt), source, context: ExecutionContext(outputByteLimit: 10))
        #expect(refused == .diskFull)
        #expect(try rig.leftovers().isEmpty)
    }

    /// No page is drawn for a file that may not be copied.
    @Test func aFileThatMayNotBeCopiedNeedsItsOwnerPassword() async throws {
        let reader = Reader([.success("seen")])
        let rig = try rig(.txt, reader)
        let source = try PDFFixtures.restrictionsOnly(in: rig.dir.url, owner: owner)
        #expect(try await rig.refusal(.convert(.txt), source) == .permissionNeeded(.extract, input: 0))
        #expect(reader.calls == 0)
        #expect(
            try await rig.refusal(.convert(.txt), source, JobSecrets(input: JobSecret(utf8: owner))) == nil)
    }

    @Test(arguments: ["typed", "other form"])
    func aLockedFileIsReadWithItsPassword(form: String) async throws {
        let rig = try rig(.txt, Reader([.success("seen")]))
        let source = try r6File(in: rig.dir.url, user: form == "typed" ? user : "caf\u{E9}-\(user)")
        let typed = form == "typed" ? user : "cafe\u{301}-\(user)"
        #expect(try await rig.refusal(.convert(.txt), source) == .passwordRequired)
        let (output, plan) = try await rig.run(.convert(.txt), source, JobSecrets(input: JobSecret(utf8: typed)))
        #expect(output.byteCount > 0 && plan.notes == [.passwordRemoved])
        #expect(!holds(try JSONEncoder().encode(plan), typed))
        #expect(
            try FileManager.default.contentsOfDirectory(
                atPath: rig.workspace.stagedFile.deletingLastPathComponent().path) == ["staged.txt"])
    }

    @Test func moreThan500PagesAreRefused() async throws {
        let rig = try rig(.txt)
        let source = try PDFFixtures.manyPages(in: rig.dir.url, name: "X.pdf", pages: 501)
        #expect(try await rig.refusal(.convert(.txt), source) == .unsupportedInput(.tooManyPages))
    }

    @Test(arguments: [Data(), Data([0xFF, 0xFE, 0x41])])
    func verifyWantsTextThatCanBeRead(bytes: Data) async throws {
        let rig = try rig(.txt)
        let (output, plan) = try await rig.run(.convert(.txt), try PDFFixtures.lines(in: rig.dir.url, lines))
        try bytes.write(to: output.url)
        await #expect(throws: JobError.verificationFailed(PDFEngine.textMessage)) {
            try await rig.engine.verify(output, plan: plan, secrets: nil)
        }
    }
}
