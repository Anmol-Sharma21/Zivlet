import Foundation
import Synchronization
import Testing
import ZivletCore
import ZivletEngineKit

@testable import ZivletRuntime

@Suite("PDF tool requests from dropped files")
struct PDFToolRequestTests {
    private func plan(_ urls: [URL], _ spec: PDFToolSpec, in box: Sandbox) -> RequestPlan {
        JobRequestFactory(fallbackFolder: box.dir).pdfToolRequests(for: urls, spec: spec)
    }

    private func pdfs(_ names: [String], in box: Sandbox) throws -> [URL] {
        try names.map { try box.file($0, "%PDF-1.7\n") }
    }

    @Test func aMergeIsOneJobInTheGivenOrder() throws {
        let box = try Sandbox()
        let files = try pdfs(["b.pdf", "a.pdf", "c.pdf"], in: box)

        let plan = plan(files, .merge(others: []), in: box)

        let request = try #require(plan.requests.first)
        #expect(plan.requests.count == 1 && plan.rejections.isEmpty)
        #expect(request.inputs.map(\.fileName) == ["b.pdf", "a.pdf", "c.pdf"])
        #expect(request.destination.path == box.dir.path && request.inputs.allSatisfy { $0.byteCount == 9 })
    }

    @Test(arguments: [PDFToolSpec.split(.every(2)), .compress(.light)])
    func splitAndCompressAreOneJobPerFile(spec: PDFToolSpec) throws {
        let box = try Sandbox()
        let files = try pdfs(["a.pdf", "b.pdf"], in: box) + [try box.file("c.pdf", "not a PDF")]

        let plan = plan(files, spec, in: box)

        #expect(plan.requests.map(\.input.fileName) == ["a.pdf", "b.pdf"])
        #expect(plan.requests.allSatisfy { $0.operation == .pdfTool(spec) })
        #expect(plan.rejections == [RequestRejection(url: files[2], error: .unsupportedInput(.contentMismatch))])
    }

    /// Merging what is left would give a file the person did not ask for.
    @Test func aMergeWithAFileThatIsNoPDFRunsNothing() throws {
        let box = try Sandbox()
        let files = try pdfs(["a.pdf", "b.pdf"], in: box) + [try box.media("c.png")]

        let plan = plan(files, .merge(others: []), in: box)

        #expect(plan.requests.isEmpty)
        #expect(plan.rejections == [RequestRejection(url: files[2], error: .pairNotSupported(.png, .pdf))])
    }

    @Test func aMergeOfOneFileIsRefused() throws {
        let box = try Sandbox()
        let files = try pdfs(["a.pdf"], in: box)
        let plan = plan(files, .merge(others: []), in: box)
        #expect(plan.requests.isEmpty)
        #expect(plan.rejections == [RequestRejection(url: files[0], error: .unsupportedInput(.inputCount))])
        #expect(self.plan([], .merge(others: []), in: box) == RequestPlan(requests: [], rejections: []))
    }

    @Test(arguments: [
        (InputRejection.singlePage, "This PDF has only one page."), (.inputCount, "Merge takes 2 to 100 PDFs."),
        (.badPageRange, "The pages you typed don't fit this PDF."),
        (.tooManyPages, "That's more pages than Zivlet can work through in one go."),
    ])
    func everyNewRefusalHasItsSentence(reason: InputRejection, message: String) {
        #expect(JobErrorCopy.copy(for: .unsupportedInput(reason)).message == message)
    }

    /// None of these is a fault of Zivlet's, so none may read like one.
    @Test(arguments: [
        (JobError.wrongPasswordForInput(1), "That password didn't work."),
        (.permissionNeeded(.allPermissions, input: 1), "This PDF can't be merged without its owner password."),
        (.permissionNeeded(.assemble, input: 0), "This PDF can't be split without its owner password."),
        (.permissionNeeded(.extract, input: 0), "This PDF doesn't allow copying without its owner password."),
        (.alreadyOptimal, "Already optimal: left as it is."),
        (
            .fitUnreachable(target: 10_000_000, smallest: 14_200_000),
            "Zivlet can't get this PDF under 10 MB; the smallest it made was 14.2 MB."
        ),
        (.noTextFound, "No text found."), (.recognitionUnavailable, "Text recognition isn't available right now."),
        (.recognitionFailed, "Zivlet couldn't read the text in this file."),
    ])
    func everyExpectedEndHasItsSentence(error: JobError, message: String) {
        #expect(JobErrorCopy.copy(for: error) == ErrorCopy(message))
    }

    /// The estimate is the sum of a merge's inputs: 1.5 × 300 MB + 512 MB is more than is free, 1.5 × 100 MB is not.
    @Test(arguments: [(1, true), (3, false)])
    func theFreeSpaceCheckCountsEveryInput(inputs: Int, runs: Bool) async throws {
        let megabyte = DiskPreflightTests.megabyte
        let box = try Sandbox()
        let items = try pdfs(["a.pdf", "b.pdf", "c.pdf"], in: box).map {
            try InputItem(url: $0, format: .pdf, byteCount: 100 * megabyte)
        }
        let operation = JobOperation.pdfTool(
            inputs == 1 ? .compress(.light) : .merge(others: Array(items.dropFirst())))
        let scheduler = JobScheduler(
            engines: [FakeEngine()], lanes: .standard(performanceCores: 4), records: nil,
            processes: SystemProcesses(), freeSpace: FixedFreeSpace(bytes: 800 * megabyte), clock: { .zero })
        let request = try JobRequest(input: items[0], operation: operation, destination: box.dir)
        let batch = await scheduler.submit([request])
        let last = await scheduler.collect(until: batch).states(of: request.id).last
        #expect(runs ? last?.published != nil : last == .failed(.diskFull), "\(String(describing: last))")
    }
}
