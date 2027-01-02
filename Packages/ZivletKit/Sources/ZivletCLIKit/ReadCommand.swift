import EngineVision
import Foundation
import ZivletCore
import ZivletRuntime

/// What was read from one file, or why not.
struct ReadItem<Value: Sendable>: Sendable {
    let typed: String
    let result: Result<Value, ReadFailure>
}

enum ReadFailure: Error, Sendable, Equatable {
    case cancelled
    case failed(String, isUnsupported: Bool)
}

/// Reads text or codes file by file in the worker, so that one bad file does not stop the others, and asks for the
/// password of a locked PDF when it comes to one.
struct ReadCommand: Sendable {
    let typed: [String]
    let context: CommandContext

    func text() async throws(Stop) -> [ReadItem<String>] {
        let service = context.services.text
        let languages = await Self.languages(service, context.services.textLanguages())
        return try await read(.text, isLocked: { $0 == TextError.pdfLocked }, sentence: ReadingErrorCopy.sentence) {
            url, secrets async throws(TextError) in
            let found = try await service.copyText([url], languages: languages, secrets: secrets)
            if let skipped = found.skipped.first { throw skipped.error }
            return found.text
        }
    }

    func codes() async throws(Stop) -> [ReadItem<[FoundCode]>] {
        let service = context.services.codes
        return try await read(.qr, isLocked: { $0 == CodeError.pdfLocked }, sentence: ReadingErrorCopy.sentence) {
            url, secrets async throws(CodeError) in
            let files = try await service.readCodes([url], secrets: secrets)
            guard let file = files.first else { throw .unreadable }
            if let error = file.error { throw error }
            return file.codes
        }
    }

    /// The person's choice in Settings, or English when this Mac cannot say what it reads.
    static func languages(_ text: TextService, _ choice: TextLanguageChoice) async -> [LanguageTag] {
        guard let capabilities = try? await text.capabilities() else { return [.english] }
        return RecognitionLanguages.defaults(
            preferred: Locale.preferredLanguages, inputSources: [], choice: choice, capabilities: capabilities)
    }

    private func read<Value: Sendable, Failure: Error>(
        _ verb: Verb, isLocked: (Failure) -> Bool, sentence: (Failure) -> String?,
        _ job: @escaping @Sendable (URL, JobSecrets?) async throws(Failure) -> Value
    ) async throws(Stop) -> [ReadItem<Value>] {
        var items: [ReadItem<Value>] = []
        for name in typed {
            if context.cancellation.isCancelled { throw .cancelled }
            let file: InputFile
            switch context.resolve(name, for: verb) {
            case .success(let found): file = found
            case .failure(let problem):
                let failure = ReadFailure.failed(problem.message, isUnsupported: problem.isUnsupported)
                items.append(ReadItem(typed: name, result: .failure(failure)))
                continue
            }
            var result = await run { () async throws(Failure) in try await job(file.url, nil) }
            if case .failure(let error) = result, isLocked(error), context.desk.canAsk,
                let password = try await context.desk.existing(for: name)
            {
                result = await run { () async throws(Failure) in try await job(file.url, JobSecrets(input: password)) }
            }
            if context.cancellation.isCancelled { throw .cancelled }
            items.append(ReadItem(typed: name, result: result.mapError { Self.failure(sentence($0)) }))
        }
        return items
    }

    /// Runs the job in a task of its own, which Ctrl-C cancels.
    private func run<Value: Sendable, Failure: Error>(
        _ job: @escaping @Sendable () async throws(Failure) -> Value
    ) async -> Result<Value, Failure> {
        let task = Task { () -> Result<Value, Failure> in
            do throws(Failure) {
                return .success(try await job())
            } catch {
                return .failure(error)
            }
        }
        context.cancellation.onCancel { task.cancel() }
        return await task.value
    }

    private static func failure(_ sentence: String?) -> ReadFailure {
        sentence.map { .failed($0, isUnsupported: false) } ?? .cancelled
    }
}
