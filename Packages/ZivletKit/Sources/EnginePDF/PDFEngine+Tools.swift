import Foundation
import ZivletCore
import ZivletEngineKit

/// What the PDF tools share: opening an input with the password typed for it, and the one claimed
/// output. Each tool's own rules live in `PDFEngine+Merge`, `+Split` and `+Compress`.
extension PDFEngine {
    /// One execute: where it writes, the passwords that open its inputs, and what it may be told or stopped by.
    struct Run {
        let staged: URL
        let secrets: JobSecrets?
        let context: ExecutionContext
        let flag: CancellationFlag

        func checkCancelled() throws(JobError) {
            if flag.isCancelled { throw .cancelled }
        }

        /// The free-disk guard (as MediaEngine's): the output is about the inputs' size, so one at the limit is refused
        /// before anything is written.
        func checkRoom(for bytes: Int64) throws(JobError) {
            if let limit = context.outputByteLimit, bytes >= limit { throw .diskFull }
        }
    }

    func plan(
        _ tool: PDFToolSpec, _ request: JobRequest, workspace: JobWorkspace, secrets: JobSecrets?,
        flag: CancellationFlag
    ) throws(JobError) -> ExecutionPlan {
        switch tool {
        case .merge:
            try mergePlan(request.inputs.map(\.url), workspace: workspace, secrets: secrets, flag: flag)
        case .split(let mode): try splitPlan(request.input, mode, workspace: workspace, secrets: secrets)
        case .compress(let level):
            try compressPlan(request.input.url, level, workspace: workspace, secrets: secrets)
        }
    }

    static func refuseStrayPasswords(_ secrets: JobSecrets?, for stage: Stage) throws(JobError) {
        try refuseStrayPasswords(secrets, otherInputs: (stage.pdfMerge?.sources.count ?? 1) - 1)
    }

    /// The worker's validator allows a password for any of 99 further files; only the plan knows how many there are.
    static func refuseStrayPasswords(_ secrets: JobSecrets?, otherInputs: Int) throws(JobError) {
        guard let secrets, !secrets.others.keys.allSatisfy((0..<otherInputs).contains) else { return }
        throw .internalInvariant(strayPasswordMessage)
    }

    /// The facts of an input a tool can work on. Pre-flight also answers for a file it cannot open, so a locked one
    /// without its password is refused here.
    func openInput(_ source: URL, _ typed: JobSecret?) throws(JobError) -> PDFPreflight {
        let facts = try open(source, typed)
        guard facts.encryption != .publicKey, facts.encryption != .unknown else { throw .unsupportedEncryption }
        guard facts.encryption == .none || facts.opensWithoutPassword || facts.matched != .none else {
            throw typed == nil ? .passwordRequired : .wrongPassword
        }
        return facts
    }

    /// Runs `body` with the Unicode form of `typed` that opens `source` (prepare found one, but a plan carries none).
    /// Only a password past ASCII has more than one form, so any other is used as it is.
    func withForm(
        of typed: JobSecret?, opening source: URL, _ body: (JobSecret?) throws(JobError) -> Void
    ) throws(JobError) {
        guard let typed, Self.isNotASCII(typed) else { return try body(typed) }
        var opened = false
        try PasswordForms.eachForm(of: typed) { form throws(JobError) in
            do throws(JobError) {
                _ = try inspect(source, password: form)
            } catch {
                guard error == .wrongPassword else { throw error }
                return false
            }
            opened = true
            try body(form)
            return true
        }
        guard opened else { throw .wrongPassword }
    }

    /// One shim call under the watchdog, its error as a job's.
    func guarded<Value: Sendable>(
        inputBytes: Int64, _ call: () throws(PDFEngineError) -> Value
    ) throws(JobError) -> Value {
        do throws(PDFEngineError) {
            return try watchdog.guarding(inputBytes: inputBytes, call)
        } catch {
            throw Self.jobError(error)
        }
    }
}
