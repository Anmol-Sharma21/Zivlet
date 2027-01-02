import Foundation
import ZivletCore
import ZivletIPC

extension ConversionService {
    /// Whether each dropped file is locked, in drop order, each family read by its own engine in the worker.
    public func inspectLocks(_ files: [URL]) async -> [ProtectInspection] {
        let families = files.map(ProtectFamily.init(file:))
        var answers: [URL: ProtectInspection] = [:]
        for family in Set(families.compactMap { $0 }) {
            let members = zip(files, families).filter { $0.1 == family }.map(\.0)
            answers.merge(zip(members, await inspect(members, as: family))) { first, _ in first }
        }
        return files.map { answers[$0] ?? .refused(.unsupportedInput(.unknownFormat)) }
    }

    private func inspect(_ files: [URL], as family: ProtectFamily) async -> [ProtectInspection] {
        switch family {
        case .pdf:
            await LockReading.answers(for: files) { await self.inspectPDFs($0).map(ProtectInspection.init) }
        case .office:
            await LockReading.answers(for: files) { await self.inspectOffice($0).map(ProtectInspection.init) }
        case .zip:
            await LockReading.answers(for: files) { await self.inspectArchives($0).map(ProtectInspection.init) }
        }
    }
}

/// Asks the worker about one family's files so that one file cannot spoil the others' answers: the worker refuses a
/// whole request for one unsafe file or for too many, so unsafe files are answered here and the rest go in groups.
package enum LockReading {
    package static func answers(
        for files: [URL], inspect: ([URL]) async throws -> [ProtectInspection]
    ) async -> [ProtectInspection] {
        await answers(for: files, refused: ProtectInspection.refused, inspect: inspect)
    }

    /// The same for any kind of answer; `refused` makes the one for a file that could not be asked about.
    static func answers<Answer: Sendable & Equatable>(
        for files: [URL], refused: (JobError) -> Answer, inspect: ([URL]) async throws -> [Answer]
    ) async -> [Answer] {
        var answers: [URL: Answer] = [:]
        var readable: [URL] = []
        for file in files {
            do throws(JobError) {
                _ = try InputHeader.read(file)
                try WorkerRequestValidator.checkInput(file)
                readable.append(file)
            } catch {
                answers[file] = refused(error)
            }
        }
        let limit = WorkerRequestValidator.maximumInspections
        for start in stride(from: 0, to: readable.count, by: limit) {
            let group = Array(readable[start..<min(start + limit, readable.count)])
            answers.merge(zip(group, await read(group, refused, inspect))) { first, _ in first }
        }
        return files.map { answers[$0] ?? refused(.unsupportedInput(.unreadable)) }
    }

    private static func read<Answer: Sendable & Equatable>(
        _ group: [URL], _ refused: (JobError) -> Answer, _ inspect: ([URL]) async throws -> [Answer]
    ) async -> [Answer] {
        let answers: [Answer]
        do {
            answers = try await inspect(group)
        } catch {
            answers = group.map { _ in refused(error as? JobError ?? .workerCrashed) }
        }
        // The worker died over one of them, and nothing says which: each is asked about alone.
        let crashed = refused(.workerCrashed)
        guard group.count > 1, answers.allSatisfy({ $0 == crashed }) else { return answers }
        var alone: [Answer] = []
        for file in group { alone += await read([file], refused, inspect) }
        return alone
    }
}
