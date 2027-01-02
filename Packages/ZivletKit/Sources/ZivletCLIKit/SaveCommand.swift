import Foundation
import ZivletCore
import ZivletEngineKit
import ZivletIPC
import ZivletRuntime

/// What a command that saves files does with them.
enum SaveJob: Sendable, Equatable {
    case convert(FormatID)
    case split(SplitMode)
    case compress(CompressLevel?)
    case extract, lock, unlock

    var verb: Verb {
        switch self {
        case .convert: .convert
        case .split: .split
        case .compress: .compress
        case .extract: .extract
        case .lock: .lock
        case .unlock: .unlock
        }
    }
}

/// Runs one job a file through the app's service, which stages, names, checks and saves exactly as the app does. A
/// file that turns out to be locked is asked about and run again.
struct SaveCommand: Sendable {
    let job: SaveJob
    let typed: [String]
    let options: OutputOptions
    let context: CommandContext

    static let weakZIP = "It was locked with ZipCrypto, which is weak and can be broken."

    func run() async throws(Stop) -> [ItemReport] {
        let inputs = typed.map { ($0, context.resolve($0, for: job.verb)) }
        let files = inputs.compactMap { try? $0.1.get() }.uniqued(by: \.url)
        try await context.place(files, options)
        let units = units(files)
        let ends = files.isEmpty ? [:] : try await ends(of: units)
        var reports: [ItemReport] = []
        for (typed, input) in inputs.uniqued(by: { (try? $0.1.get())?.url.path ?? $0.0 }) {
            switch input {
            case .failure(let problem): reports.append(problem.report(typed))
            case .success(let file):
                guard let unit = units.first(where: { $0.lead == file }) else { continue }
                reports.append(report(unit, ends[file.url]))
            }
        }
        return reports
    }

    /// The files of one job: one, or the parts of a RAR set.
    private struct Unit {
        let lead: InputFile
        let files: [InputFile]
    }

    private func units(_ files: [InputFile]) -> [Unit] {
        guard job == .extract else { return files.map { Unit(lead: $0, files: [$0]) } }
        let byURL = Dictionary(files.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
        return ConversionService.archives(among: files.map(\.url)).compactMap { urls in
            let parts = urls.compactMap { byURL[$0] }
            return parts.first.map { Unit(lead: $0, files: parts) }
        }
    }

    /// A file's last state, and whether it was given a password.
    private struct End {
        let item: BatchItem?
        let hadPassword: Bool
        let notes: [String]
    }

    private func report(_ unit: Unit, _ end: End?) -> ItemReport {
        let notes = end?.notes ?? []
        let isSet = unit.files.count > 1
        return ItemReport(
            inputs: unit.files.map(\.typed), isMerge: isSet,
            outcome: ItemReport.Outcome(end?.item?.state ?? .cancelled, hadPassword: end?.hadPassword ?? false),
            notes: notes, culprit: isSet ? unit.lead.typed : nil)
    }

    /// What a ZIP that needed its password was worth until now.
    private func weakNotes(_ file: InputFile, _ item: BatchItem?) async -> [String] {
        guard item?.state.published != nil, ProtectFamily(file: file.url) == .zip,
            case .read(let facts) = await context.services.conversions.inspectArchives([file.url]).first,
            facts.weakCount > 0
        else { return [] }
        return [Self.weakZIP]
    }

    /// Each file's end, after asking for the passwords that turned out to be missing.
    private func ends(of units: [Unit]) async throws(Stop) -> [URL: End] {
        var passwords: [URL: JobSecret] = [:]
        defer { passwords.values.forEach { $0.wipe() } }
        if job == .lock {
            let new = try await context.desk.new()
            defer { new.wipe() }
            for unit in units { passwords[unit.lead.url] = new.copy() }
        }
        var ends: [URL: BatchItem] = [:]
        var notes: [URL: [String]] = [:]
        var pending = units
        while !pending.isEmpty {
            ends.merge(await run(pending, passwords)) { $1 }
            // Before anything is asked: after a Ctrl-C there the worker is gone.
            for unit in pending where job != .lock && passwords[unit.lead.url] != nil {
                notes[unit.lead.url] = await weakNotes(unit.lead, ends[unit.lead.url])
            }
            let locked = pending.filter {
                passwords[$0.lead.url] == nil && Self.needsPassword(ends[$0.lead.url]?.state)
            }
            guard context.desk.canAsk, !context.cancellation.isCancelled else { break }
            context.progress.clear()
            do throws(Stop) {
                for unit in locked {
                    passwords[unit.lead.url] = try await context.desk.existing(for: unit.lead.typed)
                }
            } catch {
                guard error == .cancelled else { throw error }
                // What is saved is still told; what waits for its password was cancelled.
                for unit in locked { ends[unit.lead.url] = nil }
                break
            }
            pending = locked.filter { passwords[$0.lead.url] != nil }
        }
        return Dictionary(
            uniqueKeysWithValues: units.map { unit in
                // A set that was refused may be blamed on another of its parts.
                let item = ends[unit.lead.url] ?? unit.files.lazy.compactMap { ends[$0.url] }.first
                let told = (item.map(BatchPresentation.itemNotes) ?? []) + (notes[unit.lead.url] ?? [])
                return (unit.lead.url, End(item: item, hadPassword: passwords[unit.lead.url] != nil, notes: told))
            })
    }

    static func needsPassword(_ state: JobState?) -> Bool {
        guard case .failed(let error) = state else { return false }
        return error == .ownerPasswordNeeded || error.inputToUnlock != nil
    }

    private func run(_ units: [Unit], _ passwords: [URL: JobSecret]) async -> [URL: BatchItem] {
        let files = units.flatMap(\.files)
        let urls = files.map(\.url)
        let secrets = passwords.mapValues { password in
            job == .lock ? JobSecrets(newUser: password.copy()) : JobSecrets(input: password.copy())
        }.filter { urls.contains($0.key) }
        let service = context.services.conversions
        switch job {
        case .convert(let target):
            return await context.follow(files) { await service.convert(urls, to: target, secrets: secrets) }
        case .split(let mode):
            return await context.follow(files) {
                await service.runPDFTool(urls, spec: .split(mode), secrets: secrets)
            }
        case .extract: return await context.follow(files) { await service.extract(urls, secrets: secrets) }
        case .compress(let level): return await compress(files, level, secrets)
        case .lock:
            return await context.follow(files) {
                await service.protect(urls, spec: ProtectSpec(mode: .lock(nil)), secrets: secrets)
            }
        case .unlock:
            return await context.follow(files) {
                await service.protect(urls, spec: ProtectSpec(mode: .unlock), secrets: secrets)
            }
        }
    }

    /// Without a level, as the Compress window starts: lossless for a PDF whose fields or signature a lossy pass could
    /// break, else balanced.
    private func compress(
        _ files: [InputFile], _ level: CompressLevel?, _ secrets: [URL: JobSecrets]
    ) async -> [URL: BatchItem] {
        var groups: [(CompressLevel, [InputFile])] = []
        if let level {
            groups = [(level, files)]
        } else {
            let careful = await filesWithFields(files)
            groups = [(.lossless, files.filter { careful.contains($0.url) })]
            groups.append((.balanced, files.filter { !careful.contains($0.url) }))
        }
        var ends: [URL: BatchItem] = [:]
        for (level, files) in groups where !files.isEmpty && !context.cancellation.isCancelled {
            let (service, urls) = (context.services.conversions, files.map(\.url))
            let own = secrets.filter { urls.contains($0.key) }
            let states = await context.follow(files) {
                await service.runPDFTool(urls, spec: .compress(level), secrets: own)
            }
            ends.merge(states) { $1 }
        }
        return ends
    }

    private func filesWithFields(_ files: [InputFile]) async -> Set<URL> {
        var found: Set<URL> = []
        for file in files {
            let answers = await context.services.conversions.inspectPDFs([file.url])
            guard case .read(let facts) = answers.first, facts.fieldCount > 0 || facts.signatureFieldCount > 0
            else { continue }
            found.insert(file.url)
        }
        return found
    }
}
