import Foundation
import ZivletCore
import ZivletRuntime

#if DEBUG
    /// One step of the PDF smoke that is not LOCK · UNLOCK's, from its words in `steps.json`: `merge`,
    /// `split every`, `split every 4`, `split odd even`, `split 1-3, 7, 10-end`, `compress balanced`, `convert jpg`.
    public enum PDFDemoJob: Sendable, Equatable {
        case tool(PDFToolSpec)
        case convert(FormatID)

        public init?(_ text: String) {
            let words = text.split(separator: " ", maxSplits: 1).map(String.init)
            let choice = words.count == 2 ? words[1] : nil
            switch (words.first, choice) {
            case ("merge", nil): self = .tool(.merge(others: []))
            case ("split", let choice?):
                guard let mode = Self.splitMode(choice) else { return nil }
                self = .tool(.split(mode))
            case ("compress", let choice?):
                guard let level = Self.levels[choice] else { return nil }
                self = .tool(.compress(level))
            case ("convert", let choice?):
                guard let target = Self.targets.first(where: { $0.rawValue == choice }) else { return nil }
                self = .convert(target)
            default: return nil
            }
        }

        private static let levels: [String: CompressLevel] = [
            "lossless": .lossless, "light": .light, "balanced": .balanced, "strong": .strong,
        ]
        private static let targets: [FormatID] = [.jpg, .png, .txt, .md]

        private static func splitMode(_ text: String) -> SplitMode? {
            if text == "every" { return .everyPage }
            if text == "odd even" { return .oddEven }
            if text.hasPrefix("every ") {
                guard let count = Int(text.dropFirst("every ".count)), count > 0 else { return nil }
                return .every(count)
            }
            return text.first?.isNumber == true ? .ranges(text) : nil
        }

        /// Runs the step through the app's password flows and returns once its files are in place.
        public func run(
            _ files: [URL], jobs: any LockableJobs, prompter: any PasswordPrompting,
            expect: @escaping (BatchOrigin) -> Void
        ) async {
            let runner = PDFToolRunner(
                jobs: AwaitedJobs(jobs: jobs), prompter: prompter, expect: expect, present: { _, _ in })
            let origin = BatchOrigin(point: nil)
            switch self {
            case .tool(let spec): await runner.run(PDFToolRequest(files: files, spec: spec), from: origin)
            case .convert(let target): await runner.convert(files, to: target, from: origin)
            }
        }
    }

    /// The service's jobs, but a conversion without a password returns at its end and not at its start, so that a step
    /// can list its new files.
    private struct AwaitedJobs: LockableJobs {
        let jobs: any LockableJobs

        func inspectLocks(_ files: [URL]) async -> [ProtectInspection] { await jobs.inspectLocks(files) }

        func convert(_ urls: [URL], to target: FormatID) async -> BatchID {
            _ = await jobs.convert(urls, to: target, secrets: [:])
            return BatchID()
        }

        func convert(_ files: [URL], to target: FormatID, secrets: [URL: JobSecrets]) async -> [URL: JobState] {
            await jobs.convert(files, to: target, secrets: secrets)
        }

        func runPDFTool(_ files: [URL], spec: PDFToolSpec, secrets: [URL: JobSecrets]) async -> [URL: JobState] {
            await jobs.runPDFTool(files, spec: spec, secrets: secrets)
        }
    }
#endif
