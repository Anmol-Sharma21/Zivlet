import EngineImage
import EngineMedia
import EngineVision
import Foundation
import ZivletCore
import ZivletEngineKit
import ZivletIPC
import os

/// The one entry point the app uses: dropped URLs + target → a batch, observed as `BatchSnapshot`s.
/// Refused items appear in the snapshot as failed rows, so a drop always ends with a finished snapshot.
public actor ConversionService {
    public nonisolated let snapshots: AsyncStream<BatchSnapshot>
    private let feed: AsyncStream<BatchSnapshot>.Continuation
    private let scheduler: JobScheduler
    private let engines: [any Engine]
    private(set) var factory: JobRequestFactory
    private var batches: [BatchID: BatchSnapshot] = [:]
    /// Finished batches with failures and what their Retry runs again (the newest few).
    var retryable: [(batch: BatchID, retry: BatchRetry)] = []
    /// The newest batches with a cancelled job, which may still have something to tell.
    private var cancelled: [BatchSnapshot] = []
    /// Hidden folders that LOCK could not remove.
    var leftByLocks: [URL] = []
    /// The files of each merge that runs, whose batch has one row only.
    var mergeFiles: [BatchID: [URL]] = [:]
    /// Callers of `protect` waiting for their batch to finish.
    private var finishWaiters: [BatchID: CheckedContinuation<BatchSnapshot, Never>] = [:]
    static let retryLimit = 20
    private var listener: Task<Void, Never>?
    private let loadMonitor: SystemLoadMonitor?
    private let loadFeed: Task<Void, Never>?
    let worker: WorkerSelection?
    private let recognitionLanguages: @Sendable () async -> [LanguageTag]
    private let recognitionIsPrepared: @Sendable () async -> Bool
    let locker: LockService?
    /// LOCK's running batches of any files.
    var lockTasks: [BatchID: Task<Void, Never>] = [:]
    /// All the files of each running job that has more than its source: a new archive's items, a RAR set's parts.
    var members: [BatchID: [JobID: [URL]]] = [:]

    /// `engines` answer `unavailableTargets`; the scheduler has its own list. `loadMonitor` (kept alive here) narrows
    /// the scheduler's lanes under memory pressure and Low Power. `recognitionLanguages` is Copy Text's choice, for the
    /// scanned pages of a PDF converted to text, and `recognitionIsPrepared` whether its one-time warm-up has run.
    public init(
        scheduler: JobScheduler, engines: [any Engine] = [], factory: JobRequestFactory = JobRequestFactory(),
        loadMonitor: SystemLoadMonitor? = nil, worker: WorkerSelection? = nil, locker: LockService? = nil,
        recognitionLanguages: @escaping @Sendable () async -> [LanguageTag] = { [.english] },
        recognitionIsPrepared: @escaping @Sendable () async -> Bool = { true }
    ) {
        (snapshots, feed) = AsyncStream.makeStream(of: BatchSnapshot.self)
        self.worker = worker
        self.recognitionLanguages = recognitionLanguages
        self.recognitionIsPrepared = recognitionIsPrepared
        self.locker = locker
        self.scheduler = scheduler
        self.engines = engines
        self.factory = factory
        self.loadMonitor = loadMonitor
        loadFeed = loadMonitor.map { monitor in
            Task { [scheduler] in
                for await load in monitor.loads { await scheduler.apply(load) }
            }
        }
    }

    /// The production wiring: the image engine in the worker and nowhere else; the media engine
    /// in-process (ffmpeg is already its own process); standard lanes, job records on disk, live system load.
    public static func standard(
        worker: WorkerSelection = .standard(),
        recognitionLanguages: @escaping @Sendable () async -> [LanguageTag] = { [.english] },
        recognitionIsPrepared: @escaping @Sendable () async -> Bool = { true }
    ) -> ConversionService {
        let engines = standardEngines(worker: worker)
        return ConversionService(
            scheduler: JobScheduler(engines: engines), engines: engines, loadMonitor: SystemLoadMonitor(),
            worker: worker, locker: LockService(selection: worker), recognitionLanguages: recognitionLanguages,
            recognitionIsPrepared: recognitionIsPrepared)
    }

    /// The PDF engine as the app sees it: in the worker only.
    static func pdfEngine(_ worker: WorkerSelection) -> WorkerOnlyEngine {
        WorkerOnlyEngine(
            id: .pdf, pairs: ConversionPair.convertedFromPDF.union([.protectPDF]), selection: worker)
    }

    /// The production engines, in the order they are asked.
    static func standardEngines(worker: WorkerSelection) -> [any Engine] {
        let caches = URL.cachesDirectory.appending(
            path: "app.zivlet.Zivlet/Capabilities", directoryHint: .isDirectory)
        return [
            WorkerRoutedEngine(local: ImageEngine(), selection: worker),
            MediaEngine(capabilityCache: caches),
            pdfEngine(worker),
            WorkerOnlyEngine(id: .office, pairs: ConversionPair.protectOffice, selection: worker),
            WorkerOnlyEngine(
                id: .archive, pairs: ConversionPair.archives.union(ConversionPair.extractions), selection: worker),
        ]
    }

    /// Where conversions run, for Diagnostics.
    public func workerStatus() async -> WorkerStatus {
        guard let worker else { return .unavailable(reason: "no worker in this build") }
        return await worker.status
    }

    /// The `drop→admit` signpost covers checking the drop and handing its jobs to the scheduler.
    @discardableResult
    public func convert(_ urls: [URL], to target: FormatID) async -> BatchID {
        let signposter = JobSignposts.signposter
        let admission = signposter.beginInterval("drop→admit", id: signposter.makeSignpostID())
        listen()
        let batch = BatchID()
        let (plan, snapshot) = await conversion(of: urls, to: target, as: batch)
        batches[batch] = snapshot
        feed.yield(snapshot)
        await scheduler.submit(plan.requests, as: batch)
        signposter.endInterval("drop→admit", admission)
        return batch
    }

    /// Catalog targets that no engine can produce from any source on this machine, for the wheel's capability
    /// snapshot: no libvorbis hides OGG, no WebP encoder hides WEBP, document targets stay hidden
    /// until their engines exist.
    public func unavailableTargets(catalog: ConversionCatalog = .standard) async -> Set<FormatID> {
        var available: Set<FormatID> = []
        for pair in catalog.pairs where !available.contains(pair.target) {
            guard let engine = engines.first(where: { $0.handles(pair) }) else { continue }
            if await engine.availability(of: pair).isAvailable { available.insert(pair.target) }
        }
        return catalog.distinctTargets.subtracting(available)
    }

    /// The catalog pairs an engine handles and can run here, so the wheel offers a conversion
    /// only for sources that have one: a PDF shows none until an engine reads PDFs.
    public func availablePairs(catalog: ConversionCatalog = .standard) async -> Set<ConversionPair> {
        var available: Set<ConversionPair> = []
        for pair in catalog.pairs {
            guard let engine = engines.first(where: { $0.handles(pair) }) else { continue }
            if await engine.availability(of: pair).isAvailable { available.insert(pair) }
        }
        return available
    }

    /// Every engine's helper versions, in engine order (Settings › Advanced).
    public func helperVersions() async -> [HelperVersion] {
        var versions: [HelperVersion] = []
        for case let reporter as any HelperVersionReporting in engines { versions += await reporter.helperVersions() }
        return versions
    }

    /// LOCK · UNLOCK's jobs: one per file with that file's secrets, shown like any batch; returns each
    /// file's final state. The secrets of refused files are wiped at once; the rest as each job ends.
    public func protect(_ files: [URL], spec: ProtectSpec, secrets: [URL: JobSecrets]) async -> [URL: JobState] {
        listen()
        let batch = BatchID()
        let plan = factory.protectRequests(for: files, spec: spec)
        // A protect job's target is its own format; the card of a mixed batch goes by its first file's.
        let target = plan.requests.first?.target ?? .pdf
        let snapshot = BatchSnapshot(
            batch: batch, target: target, plan: plan, protect: spec.mode, cipher: spec.cipher)
        return await runToEnd(plan, as: snapshot, secrets: secrets)
    }

    /// A conversion of locked files with their passwords: one batch, whose end is each file's
    /// final state. Secrets are wiped as in `protect`.
    public func convert(_ files: [URL], to target: FormatID, secrets: [URL: JobSecrets]) async -> [URL: JobState] {
        listen()
        let (plan, snapshot) = await conversion(of: files, to: target, as: BatchID())
        return await runToEnd(plan, as: snapshot, secrets: secrets)
    }

    /// The jobs of a conversion and the batch they start as. Only a conversion to text waits for the settings.
    private func conversion(
        of files: [URL], to target: FormatID, as batch: BatchID
    ) async -> (RequestPlan, BatchSnapshot) {
        guard JobRequest.readsText(from: .pdf, .convert(target)) else {
            let plan = factory.requests(for: files, target: target)
            return (plan, BatchSnapshot(batch: batch, target: target, plan: plan))
        }
        let languages = await recognitionLanguages().prefix(JobRequest.maximumLanguages).map(\.identifier)
        let isPrepared = await recognitionIsPrepared()
        let plan = factory.requests(for: files, target: target, languages: languages)
        let readsPDFs = plan.requests.contains { $0.input.format == .pdf }
        let snapshot = BatchSnapshot(
            batch: batch, target: target, plan: plan, preparesRecognition: readsPDFs && !isPrepared)
        return (plan, snapshot)
    }

    /// Shows a lock of any files, whose events come from no scheduler (`ConversionService+LockAny`).
    func begin(_ snapshot: BatchSnapshot, members: [JobID: [URL]]) {
        hold(members: members, of: snapshot)
        batches[snapshot.batch] = snapshot
        feed.yield(snapshot)
    }

    func hold(members: [JobID: [URL]], of snapshot: BatchSnapshot) { self.members[snapshot.batch] = members }

    /// Shows a batch and hands its jobs to the scheduler, without waiting for their end.
    func start(_ plan: RequestPlan, as snapshot: BatchSnapshot) async {
        listen()
        batches[snapshot.batch] = snapshot
        feed.yield(snapshot)
        await scheduler.submit(plan.requests, as: snapshot.batch)
    }

    func runToEnd(
        _ plan: RequestPlan, as snapshot: BatchSnapshot, secrets: [URL: JobSecrets]
    ) async -> [URL: JobState] {
        let batch = snapshot.batch
        listen()
        let held = Self.hold(secrets, for: plan.requests)
        batches[batch] = snapshot
        feed.yield(snapshot)
        let final = await withCheckedContinuation { continuation in
            finishWaiters[batch] = continuation
            Task { await self.submit(plan.requests, as: batch, secrets: held) }
        }
        return Dictionary(
            final.items.compactMap { item in item.source.map { ($0.url, item.state) } },
            uniquingKeysWith: { first, _ in first })
    }

    private func submit(_ requests: [JobRequest], as batch: BatchID, secrets: BatchSecrets) async {
        await scheduler.submit(requests, as: batch, secrets: secrets)
    }

    /// The accepted jobs' secrets; any secret no accepted job holds is wiped now.
    static func hold(_ secrets: [URL: JobSecrets], for requests: [JobRequest]) -> BatchSecrets {
        let held = Dictionary(
            requests.compactMap { request in secrets[request.input.url].map { (request.id, $0) } },
            uniquingKeysWith: { first, _ in first })
        let kept = held.values.flatMap(\.all)
        for secret in secrets.values.flatMap(\.all) where !kept.contains(where: { $0 === secret }) { secret.wipe() }
        return BatchSecrets(held)
    }

    /// What each dropped PDF is, read in the worker without a password. With no worker, each is refused
    /// as the PDF engine missing: a PDF is never read with qpdf in the app.
    public func inspectPDFs(_ files: [URL]) async -> [PDFInspection] {
        guard let worker, case .worker(let connection, _) = await worker.choice() else {
            return files.map { _ in .refused(.engineMissing(.pdf)) }
        }
        do {
            return try await connection.inspectPDFs(files)
        } catch {
            return files.map { _ in .refused(error) }
        }
    }

    /// The same for Word, Excel and PowerPoint files.
    public func inspectOffice(_ files: [URL]) async -> [OfficeInspection] {
        guard let worker, case .worker(let connection, _) = await worker.choice() else {
            return files.map { _ in .refused(.engineMissing(.office)) }
        }
        do {
            return try await connection.inspectOffice(files)
        } catch {
            return files.map { _ in .refused(error) }
        }
    }

    /// What each dropped ZIP is, read in the worker without a password. With no worker, each is refused as the archive
    /// engine missing: libarchive never reads one in the app.
    public func inspectArchives(_ files: [URL]) async -> [ArchiveInspection] {
        guard let worker, case .worker(let connection, _) = await worker.choice() else {
            return files.map { _ in .refused(.engineMissing(.archive)) }
        }
        do {
            return try await connection.inspectArchives(files)
        } catch {
            return files.map { _ in .refused(error) }
        }
    }

    /// Settings changed the folder used when a source folder is read-only; later drops use it.
    public func use(fallbackFolder: URL) {
        factory = factory.with(fallbackFolder: fallbackFolder)
    }

    /// Saves the results of these files in the folders they are given, with no other folder to fall back to
    /// (`zivlet --out-dir`).
    public func use(outputFolders: [URL: URL]) {
        factory = factory.with(outputFolders: outputFolders)
    }

    public func cancel(_ batch: BatchID) async {
        if let task = lockTasks[batch] { return task.cancel() }
        await scheduler.cancel(batch: batch)
    }

    /// Quit: cancel everything and wait at most `limit`, then end the worker session.
    public func shutdown(within limit: Duration) async -> Bool {
        let deadline = ContinuousClock.now + limit
        async let locksStopped = stopLocks(until: deadline)
        let jobsStopped = await scheduler.shutdown(within: limit)
        let stopped = await locksStopped && jobsStopped
        worker?.workerConnection.close()
        return stopped
    }

    func listen() {
        guard listener == nil else { return }
        let events = scheduler.events
        listener = Task {
            for await event in events { self.apply(event) }
        }
    }

    func apply(_ event: JobEvent) {
        guard let batch = event.batch else { return }
        guard let snapshot = batches[batch] else { return tellLate(event, of: batch) }
        let applied = snapshot.applying(event)
        guard applied != snapshot else { return }
        let next = mergeFiles[batch].map { applied.askedAgain(ofFiles: $0.count) } ?? applied
        batches[batch] = next.isFinished ? nil : next
        if next.isFinished {
            remember(next)
            if next.cancelledCount > 0 { cancelled = (cancelled + [next]).suffix(Self.retryLimit) }
        }
        feed.yield(next)
        if next.isFinished { finishWaiters.removeValue(forKey: batch)?.resume(returning: next) }
    }
}

extension ConversionService {
    /// A cancelled job cleans up after its batch has ended; what it could not remove brings the card back.
    private func tellLate(_ event: JobEvent, of batch: BatchID) {
        guard case .leftBehind = event, let index = cancelled.firstIndex(where: { $0.batch == batch }) else { return }
        cancelled[index] = cancelled[index].applying(event)
        feed.yield(cancelled[index])
    }

    /// Hidden folders that the jobs so far could not remove; complete after `shutdown`.
    public func leftBehind() async -> [URL] { await scheduler.leftBehind + leftByLocks }
}

extension ConversionService: ProtectSubmitting {}

extension JobEvent {
    var batch: BatchID? {
        switch self {
        case .submitted(let batch, _), .changed(let batch, _, _), .noted(let batch, _, _), .leftBehind(let batch, _, _),
            .finished(let batch):
            batch
        }
    }
}
