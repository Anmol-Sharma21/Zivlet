import Foundation
import ZivletCore
import ZivletRuntime

/// Merge is one job of all the files in the order given: with one file missing it runs nothing.
struct MergeCommand: Sendable {
    let typed: [String]
    let options: OutputOptions
    let context: CommandContext

    func run() async throws(Stop) -> [ItemReport] {
        var files: [InputFile] = []
        for name in typed {
            switch context.resolve(name, for: .merge) {
            case .success(let file): files.append(file)
            case .failure(let problem):
                return [report(.failed(problem.message, isUnsupported: problem.isUnsupported), culprit: name)]
            }
        }
        try await context.place(files, options)
        return [try await merge(files)]
    }

    /// Asks for one locked file's password at a time, as the merge comes to it.
    private func merge(_ files: [InputFile]) async throws(Stop) -> ItemReport {
        var passwords: [Int: JobSecret] = [:]
        defer { passwords.values.forEach { $0.wipe() } }
        while true {
            let items = await run(files, passwords)
            guard let item = items.first(where: { $0.state.published == nil }) ?? items.first else {
                return report(.cancelled, culprit: nil)
            }
            let index = Self.blamed(item, files)
            if let index, SaveCommand.needsPassword(item.state), passwords[index] == nil, context.desk.canAsk,
                !context.cancellation.isCancelled
            {
                context.progress.clear()
                if let password = try await context.desk.existing(for: files[index].typed) {
                    passwords[index] = password
                    continue
                }
            }
            return report(
                ItemReport.Outcome(item.state, hadPassword: index.map { passwords[$0] != nil } ?? true),
                notes: item.notes.map(BatchPresentation.noteText),
                culprit: index.map { files[$0].typed })
        }
    }

    private func run(_ files: [InputFile], _ passwords: [Int: JobSecret]) async -> [BatchItem] {
        let (service, urls) = (context.services.conversions, files.map(\.url))
        let others = Dictionary(
            uniqueKeysWithValues: passwords.filter { $0.key > 0 }.map { ($0.key - 1, $0.value.copy()) })
        let secrets = JobSecrets(input: passwords[0]?.copy(), others: others)
        let states = await context.follow(files) {
            await service.runPDFTool(
                urls, spec: .merge(others: []), secrets: passwords.isEmpty ? [:] : [urls[0]: secrets])
        }
        return files.map(\.url).uniqued(by: \.self).compactMap { states[$0] }
    }

    /// The file an error is about: the one a password is for, or one that was refused. Nil for the merge as a whole.
    private static func blamed(_ item: BatchItem, _ files: [InputFile]) -> Int? {
        guard case .failed(let error) = item.state else { return nil }
        if let index = error.inputToUnlock { return files.indices.contains(index) ? index : nil }
        return item.job == nil ? files.firstIndex { $0.url == item.source?.url } : nil
    }

    private func report(_ outcome: ItemReport.Outcome, notes: [String] = [], culprit: String?) -> ItemReport {
        ItemReport(inputs: typed, isMerge: true, outcome: outcome, notes: notes, culprit: culprit)
    }
}
