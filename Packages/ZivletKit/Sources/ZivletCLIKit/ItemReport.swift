import Foundation
import ZivletCore
import ZivletRuntime

/// What became of one file, or of one merge.
struct ItemReport: Sendable, Equatable {
    enum Outcome: Sendable, Equatable {
        case saved(PublishedOutput)
        /// Already as small as it gets: nothing was saved, and nothing is wrong.
        case unchanged
        case failed(String, isUnsupported: Bool)
        case cancelled
    }

    /// The files as they were typed.
    let inputs: [String]
    var isMerge = false
    let outcome: Outcome
    var notes: [String] = []
    /// The file of a merge that is to blame.
    var culprit: String?

    var json: JSONValue {
        let input: [String: JSONValue] =
            isMerge ? ["inputs": .array(inputs.map(JSONValue.string))] : ["input": .string(inputs[0])]
        let notes: [String: JSONValue] = notes.isEmpty ? [:] : ["notes": .array(notes.map(JSONValue.string))]
        return .object(input.merging(notes) { $1 }.merging(result) { $1 })
    }

    private var result: [String: JSONValue] {
        switch outcome {
        case .saved(let output):
            let files: [String: JSONValue] = output.itemCount.map { ["files": .integer(Int64($0))] } ?? [:]
            let doubt: [String: JSONValue] =
                output.skipped?.mayBeIncomplete == true ? ["mayBeIncomplete": .bool(true)] : [:]
            return files.merging(doubt) { $1 }.merging([
                "output": .string(output.url.path), "bytes": .integer(output.byteCount),
            ]) { $1 }
        case .unchanged: return ["unchanged": .bool(true)]
        case .failed(let message, _): return ["error": .string(message)]
        case .cancelled: return ["error": .string("Cancelled.")]
        }
    }
}

extension ItemReport.Outcome {
    /// The engines call a missing password a wrong one; without one given, the sentence says that it is missing.
    init(_ state: JobState, hadPassword: Bool) {
        switch state {
        case .failed(.wrongPassword) where !hadPassword, .failed(.wrongPasswordForInput) where !hadPassword:
            self = .init(.failed(.passwordRequired), hadPassword: false)
        case .succeeded(let output): self = .saved(output)
        case .failed(.alreadyOptimal): self = .unchanged
        case .failed(.cancelled): self = .cancelled
        case .failed(let error):
            self = .failed(JobErrorCopy.copy(for: error).message, isUnsupported: Self.isUnsupported(error))
        default: self = .cancelled
        }
    }

    private static func isUnsupported(_ error: JobError) -> Bool {
        switch error {
        case .pairNotSupported, .routeUnavailable, .unsupportedInput(.unknownFormat),
            .unsupportedInput(.unsupportedCompression):
            true
        default: false
        }
    }

    var isFailure: Bool {
        switch self {
        case .failed, .cancelled: true
        case .saved, .unchanged: false
        }
    }

    var isUnsupported: Bool {
        guard case .failed(_, let isUnsupported) = self else { return false }
        return isUnsupported
    }
}

extension ExitCode {
    /// 130 after a Ctrl-C, whatever was saved before it. 3 only when nothing else happened: with one
    /// file saved or one real failure it is 1.
    init(_ outcomes: [ItemReport.Outcome]) {
        let failures = outcomes.filter(\.isFailure)
        self =
            outcomes.contains(.cancelled)
            ? .cancelled
            : failures.isEmpty
                ? .success
                : failures.count == outcomes.count && failures.allSatisfy(\.isUnsupported)
                    ? .unsupported : .someFailed
    }
}
