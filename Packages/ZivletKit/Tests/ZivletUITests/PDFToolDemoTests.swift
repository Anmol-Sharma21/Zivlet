import Foundation
import Testing
import ZivletCore
import ZivletRuntime

@testable import ZivletUI

#if DEBUG
    /// The DEBUG steps of the PDF demo and the window states for screenshots.
    @Suite("PDF tools in the smoke and the captures (DEBUG)")
    @MainActor
    struct PDFToolDemoTests {
        @Test(arguments: [
            ("merge", PDFDemoJob.tool(.merge(others: []))),
            ("split every", .tool(.split(.everyPage))),
            ("split every 4", .tool(.split(.every(4)))),
            ("split odd even", .tool(.split(.oddEven))),
            ("split 1-3, 7, 10-end", .tool(.split(.ranges("1-3, 7, 10-end")))),
            ("compress lossless", .tool(.compress(.lossless))),
            ("compress light", .tool(.compress(.light))),
            ("compress balanced", .tool(.compress(.balanced))),
            ("compress strong", .tool(.compress(.strong))),
            ("convert jpg", .convert(.jpg)),
            ("convert md", .convert(.md)),
        ])
        func aStepNamesItsJob(text: String, job: PDFDemoJob) {
            #expect(PDFDemoJob(text) == job)
        }

        @Test(arguments: [
            "", "merge 2", "split", "split every 0", "split every four", "compress", "compress max",
            "convert", "convert exe", "convert pdf", "lock",
        ])
        func anythingElseIsRefused(text: String) {
            #expect(PDFDemoJob(text) == nil)
        }

        @Test func everyWindowStateShowsWhatItIsNamedFor() {
            let reasons = Dictionary(
                uniqueKeysWithValues: PDFToolPreview.allCases.map { preview in
                    (preview, preview.content().model)
                })
            for (preview, model) in reasons where preview != .splitRangeError {
                #expect(model.canApply, "\(preview)")
            }
            #expect(reasons[.splitRangeError]?.canApply == false)
            #expect(reasons[.mergeLocked]?.title == "Merge PDFs")
            #expect(reasons[.compressFields]?.title == "Compress PDF")
        }

        /// A step lists its new files, so it must not return while a conversion still runs.
        @Test func aStepReturnsOnlyOnceItsConversionEnded() async {
            let jobs = SlowJobs()
            await PDFDemoJob.convert(.jpg).run(
                [URL(fileURLWithPath: "/a.pdf")], jobs: jobs, prompter: NoPrompter(), expect: { _ in })
            #expect(await jobs.ended == 1)
        }

        /// What was read of the files must not change once the window is open: a capture would differ run to run.
        @Test(arguments: PDFToolPreview.allCases)
        func aStateStaysAsItOpened(preview: PDFToolPreview) async {
            let content = preview.content()
            let opened = content.model
            for _ in 0..<20 { await Task.yield() }
            #expect(content.model == opened)
        }
    }

    /// Ends each conversion some time after it began; a plain one reports its start only.
    private actor SlowJobs: LockableJobs {
        private(set) var ended = 0

        func inspectLocks(_ files: [URL]) async -> [ProtectInspection] { files.map { _ in .plain } }
        func convert(_ urls: [URL], to target: FormatID) async -> BatchID { BatchID() }

        func convert(_ files: [URL], to target: FormatID, secrets: [URL: JobSecrets]) async -> [URL: JobState] {
            for _ in 0..<5 { await Task.yield() }
            ended += 1
            return [:]
        }

        func runPDFTool(_ files: [URL], spec: PDFToolSpec, secrets: [URL: JobSecrets]) async -> [URL: JobState] { [:] }
    }

    private final class NoPrompter: PasswordPrompting {
        func ask(_ request: PasswordRequest) async -> PasswordAnswer { .cancelled }
        func retry(_ request: PasswordRequest, failed: [String]) async -> PasswordAnswer { .cancelled }
    }
#endif
