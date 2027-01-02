import Foundation
import ZivletCore
import ZivletEngineKit
import ZivletIPC
import ZivletRuntime

/// `lock`: files that have a lock of their own get it, and anything else goes into a locked AES-256 ZIP, one for
/// everything or one for each, as LOCK in the app does.
struct LockCommand: Sendable {
    let typed: [String]
    let shape: LockShape
    let options: OutputOptions
    let context: CommandContext

    func run() async throws(Stop) -> [ItemReport] {
        let inputs = typed.map { ($0, context.resolveAny($0)) }
        guard shape != .asFits || !inputs.allSatisfy(Self.hasOwnLock) else {
            return try await SaveCommand(job: .lock, typed: typed, options: options, context: context).run()
        }
        let files = inputs.compactMap { try? $0.1.get() }.uniqued(by: \.url)
        guard files.count <= ArchiveCreateJob.memberCounts.upperBound else { throw .usage(Self.tooMany) }
        if shape == .zipEach { return try await zipEach(inputs, files) }
        // An archive that lacks one of them would be worse than none.
        for case (let name, .failure(let problem)) in inputs {
            return [report(typed, .failed(problem.message, isUnsupported: problem.isUnsupported), culprit: name)]
        }
        let item = try await lock([files])[files[0].url]
        return [report(files.map(\.typed), item)]
    }

    private func zipEach(
        _ inputs: [(String, Result<InputFile, RefusedInput>)], _ files: [InputFile]
    ) async throws(Stop) -> [ItemReport] {
        let items = files.isEmpty ? [:] : try await lock(files.map { [$0] })
        return inputs.uniqued(by: { (try? $0.1.get())?.url.path ?? $0.0 }).map { name, input in
            switch input {
            case .failure(let problem): problem.report(name)
            case .success(let file): report([name], items[file.url])
            }
        }
    }

    /// One ZIP for each group; the results by each group's first file.
    private func lock(_ groups: [[InputFile]]) async throws(Stop) -> [URL: BatchItem] {
        let files = groups.flatMap(\.self)
        try await context.place(files, options)
        let password = try await context.desk.new()
        let secrets = JobSecrets(newUser: password)
        defer { secrets.wipeAll() }
        let (service, archives) = (context.services.conversions, groups.map { $0.map(\.url) })
        return await context.follow(files) {
            await service.lockAny(archives, secrets: secrets)
            return [:]
        }
    }

    private func report(_ inputs: [String], _ item: BatchItem?) -> ItemReport {
        report(
            inputs, ItemReport.Outcome(item?.state ?? .cancelled, hadPassword: true),
            notes: item.map(BatchPresentation.itemNotes) ?? [], culprit: nil)
    }

    private func report(
        _ inputs: [String], _ outcome: ItemReport.Outcome, notes: [String] = [], culprit: String?
    ) -> ItemReport {
        ItemReport(inputs: inputs, isMerge: inputs.count > 1, outcome: outcome, notes: notes, culprit: culprit)
    }

    /// Told by the name alone, so that a file that is missing is reported as what it was meant to be.
    private static func hasOwnLock(_ name: String, _ input: Result<InputFile, RefusedInput>) -> Bool {
        let isFolder = (try? input.get())?.url.hasDirectoryPath ?? false
        return !isFolder && ProtectFamily(file: URL(filePath: name, directoryHint: .notDirectory)) != nil
    }

    private static let tooMany = UsageError(
        "Zivlet locks up to \(ArchiveCreateJob.memberCounts.upperBound) items at a time. Put them in a folder and lock that.",
        verb: .lock)
}
