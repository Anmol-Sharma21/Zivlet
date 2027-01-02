import CoreGraphics
import Foundation
import ZivletCore
import ZivletRuntime

/// Merge, Split and Compress of a drop that may hold locked PDFs. Split and Compress go the way of
/// a conversion: what opens without a password in one batch at once, each locked file as its own job after its sheet.
/// A merge is one job: every locked file is asked for first, in the window's order, and a password that did not work
/// is asked for again without typing the others again. Cancel runs no merge.
@MainActor
public struct PDFToolFlow {
    /// `ConversionService.runPDFTool`: runs to the end, wipes the secrets it was given, and answers for each file; a
    /// merge answers for its first one.
    public typealias Submit = ([URL], PDFToolSpec, [URL: JobSecrets]) async -> [URL: JobState]
    public typealias Outcome = LockedConversionFlow.Outcome

    private let inspect: ProtectFlow.Inspect
    private let prompter: any PasswordPrompting
    private let submit: Submit

    public init(inspect: @escaping ProtectFlow.Inspect, prompter: any PasswordPrompting, submit: @escaping Submit) {
        self.inspect = inspect
        self.prompter = prompter
        self.submit = submit
    }

    @discardableResult
    public func run(_ spec: PDFToolSpec, on files: [URL], near point: CGPoint?) async -> Outcome {
        spec.isMerge ? await merge(files, near: point) : await runEach(spec, files, near: point)
    }

    private func runEach(_ spec: PDFToolSpec, _ files: [URL], near point: CGPoint?) async -> Outcome {
        let submit = submit
        var openFiles: Task<Void, Never>?
        let flow = LockedConversionFlow(
            inspect: inspect, prompter: prompter, mayNeedOwner: spec.needsPermission,
            submitPlain: { files in openFiles = Task { _ = await submit(files, spec, [:]) } },
            attempt: { file, secrets in await submit([file], spec, [file: secrets])[file] ?? .cancelled })
        let outcome = await flow.run(files, near: point)
        await openFiles?.value
        return outcome
    }

    // MARK: Merge

    private func merge(_ files: [URL], near point: CGPoint?) async -> Outcome {
        guard let first = files.first else { return Outcome(skipped: [], unavailable: false) }
        var sheets = MergeSheets(files: files, prompter: prompter, near: point)
        defer { sheets.wipe() }
        for (index, found) in await inspect(files).enumerated() where found == .locked(restrictionsOnly: false) {
            if let refused = await sheets.ask(.password(input: index)) { return refused }
        }
        while !Task.isCancelled {
            let state = await submit(files, .merge(others: []), [first: sheets.copies()])[first] ?? .cancelled
            guard let need = PDFLockClassifier.need(after: state), files.indices.contains(need.input) else { break }
            if let refused = await sheets.ask(need) { return refused }
        }
        return Outcome(skipped: [], unavailable: false)
    }
}

/// The passwords typed for one merge, by its files' order, and the sheet each came from. They outlive a job that fails,
/// so each job gets copies, which it wipes.
@MainActor
private struct MergeSheets {
    let files: [URL]
    let prompter: any PasswordPrompting
    let near: CGPoint?
    private var typed: [Int: JobSecret] = [:]
    private var requests: [Int: PasswordRequest] = [:]

    init(files: [URL], prompter: any PasswordPrompting, near: CGPoint?) {
        self.files = files
        self.prompter = prompter
        self.near = near
    }

    /// Asks for one file's password; nil when there is one now, or how the merge ends without it.
    mutating func ask(_ need: PDFLockNeed) async -> LockedConversionFlow.Outcome? {
        let index = need.input
        let earlier = requests[index]
        let request = Self.request(need, for: files[index].lastPathComponent, near: near, after: earlier)
        let isAgain = request == earlier
        requests[index] = request
        let answer = isAgain ? await prompter.retry(request, failed: request.files) : await prompter.ask(request)
        guard case .secrets(let secrets, _, _, _, _) = answer, let secret = secrets.forInput.input else {
            return LockedConversionFlow.Outcome(skipped: [files[index]], unavailable: answer == .unavailable)
        }
        typed.updateValue(secret, forKey: index)?.wipe()
        return nil
    }

    /// A wrong owner password is asked for in the owner sheet again.
    private static func request(
        _ need: PDFLockNeed, for name: String, near point: CGPoint?, after earlier: PasswordRequest?
    ) -> PasswordRequest {
        switch need {
        case .owner(let reason, _): PasswordRequest(mode: .ownerNeeded, files: [name], near: point, reason: reason)
        case .password: earlier ?? PasswordRequest(mode: .open, files: [name], near: point)
        }
    }

    /// The job's own passwords: the first file's is its input's, the others count from the second file.
    func copies() -> JobSecrets {
        let others = typed.filter { $0.key > 0 }.map { ($0.key - 1, $0.value.copy()) }
        return JobSecrets(input: typed[0]?.copy(), others: Dictionary(uniqueKeysWithValues: others))
    }

    func wipe() { typed.values.forEach { $0.wipe() } }
}

extension PDFToolSpec {
    var isMerge: Bool { if case .merge = self { true } else { false } }

    /// Compress keeps a file's encryption and restrictions as they are, so it needs no permission.
    fileprivate var needsPermission: Bool { if case .compress = self { false } else { true } }
}
