import EngineVision
import Foundation
import Synchronization
import ZivletCore
import ZivletEngineKit
import ZivletIPC
import os

/// The app's side of the worker. It opens a session lazily at the first call and keeps it.
/// A session that ends with calls in flight fails each of them with `.workerCrashed` (the channel's contract) and is
/// dropped and closed, so the next call opens a new one; a session the worker ends while idle fails nothing. After
/// `close()` (quit) no call opens a session again: each throws `.cancelled`. Events are routed by job to the context
/// of the call that runs it, in order among themselves; they are best-effort, since XPC does not order them against
/// the step's reply, and one that comes after the reply is dropped (the reply carries the outcome). A cancelled Swift
/// task sends `.cancel(job)` on the session its request went to, never on a new one; the worker remembers a cancel
/// that overtakes its request. Every request that does work in the worker passes `isolation`, so a crash retry runs
/// there alone; pings, capabilities and cancels never wait.
public final class WorkerConnection: Sendable {
    static let logger = Logger(subsystem: "app.zivlet.Zivlet", category: "scheduler")

    private struct Session {
        let id: Int
        let channel: any WorkerChannel
    }

    private struct State {
        var session: Session?
        var opened = 0
        var closed = false
        var routes: [JobID: ExecutionContext] = [:]
    }

    private let transport: any WorkerTransport
    /// Shared by every user of this worker: conversions, Copy Text, Read QR and pre-flight.
    let isolation = WorkerIsolation()
    private let state = Mutex(State())
    private let opening = Mutex(())

    /// How long a cancelled request may go unanswered: an engine looks for a cancel between its steps, and one step (a
    /// large page) may take seconds. A first text recognition may be lost to it while macOS prepares the model.
    public static let cancelGrace: Duration = .seconds(10)
    private let cancelGrace: Duration

    public init(transport: any WorkerTransport, cancelGrace: Duration = WorkerConnection.cancelGrace) {
        self.transport = transport
        self.cancelGrace = cancelGrace
    }

    public func ping() async throws(JobError) -> (pid: Int32, osBuild: String) {
        guard case .pong(let pid, let osBuild) = try await send(.ping) else { throw Self.unexpected("ping") }
        return (pid, osBuild)
    }

    public func capabilities() async throws(JobError) -> WorkerCapabilities {
        guard case .capabilities(let capabilities) = try await send(.capabilities) else {
            throw Self.unexpected("capabilities")
        }
        return capabilities
    }

    /// `secrets` are the job's own: their wire form is made here, right before the one request that
    /// carries them, and is not kept.
    public func prepare(_ request: JobRequest, workspace: JobWorkspace, secrets: JobSecrets? = nil)
        async throws(JobError) -> ExecutionPlan
    {
        let message = WorkerRequest.prepare(request, workspace, secrets: WireSecrets(secrets))
        guard case .planned(let plan) = try await cancellable(message, job: request.id) else {
            throw Self.unexpected("prepare")
        }
        guard PlanNote.arePlanned(plan.notes) else {
            throw .internalInvariant("The worker answered prepare with notes no plan has.")
        }
        return plan
    }

    public func execute(_ plan: ExecutionPlan, job: JobID, context: ExecutionContext, secrets: JobSecrets? = nil)
        async throws(JobError) -> StagedOutput
    {
        state.withLock { $0.routes[job] = context }
        defer { _ = state.withLock { $0.routes.removeValue(forKey: job) } }
        let request = WorkerRequest.execute(
            job, plan, outputByteLimit: context.outputByteLimit, secrets: WireSecrets(secrets))
        guard case .staged(let output) = try await cancellable(request, job: job) else {
            throw Self.unexpected("execute")
        }
        guard PlanNote.areFindings(output.foundNotes, itemCount: output.itemCount) else {
            throw .internalInvariant("The worker answered execute with notes it cannot have found.")
        }
        return output
    }

    public func verify(_ output: StagedOutput, plan: ExecutionPlan, secrets: JobSecrets? = nil) async throws(JobError) {
        guard case .verified = try await work(.verify(output, plan, secrets: WireSecrets(secrets))) else {
            throw Self.unexpected("verify")
        }
    }

    /// Pre-flight of dropped PDFs in the worker, with no password.
    public func inspectPDFs(_ files: [URL]) async throws(JobError) -> [PDFInspection] {
        guard case .inspected(let answers) = try await work(.inspectPDFs(files)), answers.count == files.count else {
            throw Self.unexpected("inspectPDFs")
        }
        return answers
    }

    /// The same for Word, Excel and PowerPoint files.
    public func inspectOffice(_ files: [URL]) async throws(JobError) -> [OfficeInspection] {
        guard case .inspectedOffice(let answers) = try await work(.inspectOffice(files)),
            answers.count == files.count
        else { throw Self.unexpected("inspectOffice") }
        return answers
    }

    /// What dropped ZIPs are, read in the worker with no password.
    public func inspectArchives(_ files: [URL]) async throws(JobError) -> [ArchiveInspection] {
        guard case .inspectedArchives(let answers) = try await work(.inspectArchives(files)),
            answers.count == files.count
        else { throw Self.unexpected("inspectArchives") }
        return answers
    }

    /// One new locked ZIP of files and folders, staged and checked.
    public func createArchive(
        _ job: ArchiveCreateJob, in workspace: JobWorkspace, context: ExecutionContext, secrets: JobSecrets
    ) async throws(JobError) -> StagedOutput {
        state.withLock { $0.routes[job.id] = context }
        defer { _ = state.withLock { $0.routes.removeValue(forKey: job.id) } }
        let request = WorkerRequest.createArchive(
            job, workspace, outputByteLimit: context.outputByteLimit, secrets: WireSecrets(secrets))
        guard case .staged(let output) = try await cancellable(request, job: job.id) else {
            throw Self.unexpected("createArchive")
        }
        return output
    }

    /// A Copy Text job. Transport failures throw (`.workerCrashed` among them, for the caller's retry);
    /// the worker's own outcome is the result. Progress arrives unthrottled and in order, best-effort.
    public func recognizeText(
        _ job: TextJob, secrets: JobSecrets? = nil, progress: @escaping @Sendable (Double) -> Void
    ) async throws(JobError) -> Result<RecognizedText, TextError> {
        let sink = ProgressSink(interval: .zero) { progress($0.fraction ?? 0) }
        state.withLock { $0.routes[job.id] = ExecutionContext(progress: sink) }
        defer { _ = state.withLock { $0.routes.removeValue(forKey: job.id) } }
        switch try await cancellable(.recognizeText(job, secrets: WireSecrets(secrets)), job: job.id) {
        case .text(let text): return .success(text)
        case .textFailed(let error): return .failure(error)
        default: throw Self.unexpected("recognizeText")
        }
    }

    /// Read QR's job; its progress is the share of files done.
    public func readCodes(
        _ job: CodeJob, secrets: JobSecrets? = nil, progress: @escaping @Sendable (Double) -> Void
    ) async throws(JobError) -> Result<[FileCodes], CodeError> {
        let sink = ProgressSink(interval: .zero) { progress($0.fraction ?? 0) }
        state.withLock { $0.routes[job.id] = ExecutionContext(progress: sink) }
        defer { _ = state.withLock { $0.routes.removeValue(forKey: job.id) } }
        switch try await cancellable(.readCodes(job, secrets: WireSecrets(secrets)), job: job.id) {
        case .codes(let files): return .success(files)
        case .codesFailed(let error): return .failure(error)
        default: throw Self.unexpected("readCodes")
        }
    }

    public func textCapabilities() async throws(JobError) -> Result<VisionCapabilities, TextError> {
        switch try await send(.textCapabilities) {
        case .textCapabilities(let capabilities): return .success(capabilities)
        case .textFailed(let error): return .failure(error)
        default: throw Self.unexpected("textCapabilities")
        }
    }

    /// The warm-up stops in the worker when the calling task is cancelled.
    public func warmUpText(_ languages: [LanguageTag]) async throws(JobError) -> Result<Void, TextError> {
        let job = JobID()
        // Not ended for it: one step prepares the model, and nobody waits for a cancelled warm-up.
        switch try await cancellable(.warmUpText(job, languages), job: job, grace: nil) {
        case .accepted: return .success(())
        case .textFailed(let error): return .failure(error)
        default: throw Self.unexpected("warmUpText")
        }
    }

    /// One request; a `.failed` reply is thrown.
    public func send(_ request: WorkerRequest) async throws(JobError) -> WorkerReply {
        try await send(request, on: try currentSession())
    }

    /// One request that does work in the worker, beside other work (or alone, inside a retry).
    private func work(_ request: WorkerRequest) async throws(JobError) -> WorkerReply {
        try await isolation.shared { () async throws(JobError) in
            try await watched(request, job: nil, grace: cancelGrace)
        }
    }

    /// Drops the current session without latching (the worker did not answer in time): the next call opens a new one.
    public func reset() {
        let session = state.withLock { state in
            defer { state.session = nil }
            return state.session
        }
        session?.channel.close()
    }

    /// Ends the session (quit). No later call opens another: each throws `.cancelled`.
    public func close() {
        let session = state.withLock { state in
            defer {
                state.session = nil
                state.closed = true
            }
            return state.session
        }
        session?.channel.close()
    }

    /// Delivers one event to the job's context; an event for a job nobody waits for is dropped.
    func route(_ event: WorkerEvent) {
        guard let context = state.withLock({ $0.routes[event.job] }) else {
            Self.logger.debug("Worker event for an unknown job dropped: \(event.job, privacy: .public)")
            return
        }
        switch event {
        case .progress(_, let progress): context.progress.report(progress)
        // The worker may start nothing, and the app ends the helpers it knows of, so it takes no PID from it.
        case .spawned: Self.logger.error("The worker named a process; ignored")
        }
    }

    private func send(_ request: WorkerRequest, on session: Session) async throws(JobError) -> WorkerReply {
        let reply: WorkerReply
        do {
            reply = try await session.channel.send(request)
        } catch {
            if error == .workerCrashed { drop(session.id, closing: session.channel) }
            throw error
        }
        guard case .failed(let error) = reply else { return reply }
        let accepted = WorkerErrors.accepted(error)
        if accepted != error {
            Self.logger.error("The worker failed: \(String(describing: error), privacy: .private)")
        }
        throw accepted
    }

    /// A request whose job stops in the worker when the calling task is cancelled.
    private func cancellable(_ request: WorkerRequest, job: JobID) async throws(JobError) -> WorkerReply {
        try await cancellable(request, job: job, grace: cancelGrace)
    }

    private func cancellable(_ request: WorkerRequest, job: JobID, grace: Duration?) async throws(JobError)
        -> WorkerReply
    {
        try await isolation.shared { () async throws(JobError) in
            try await watched(request, job: job, grace: grace)
        }
    }

    /// The session is open before the cancellation handler is, so a cancel always has the request's session to go to;
    /// one that comes before the request is sent is caught by the check inside. A worker that has not answered `grace`
    /// after the cancel is ended; its other jobs are tried again, as after a crash.
    private func watched(_ request: WorkerRequest, job: JobID?, grace: Duration?) async throws(JobError) -> WorkerReply
    {
        if Task.isCancelled { throw .cancelled }
        let session = try currentSession()
        let answer = Answer()
        let result = await withTaskCancellationHandler {
            await Result { () async throws(JobError) -> WorkerReply in
                defer { answer.came() }
                if Task.isCancelled { throw .cancelled }
                return try await send(request, on: session)
            }
        } onCancel: {
            if let job { Task { await Self.sendCancel(job, on: session.channel) } }
            if let grace { Task { await Self.end(session, unless: answer, after: grace) } }
        }
        if Task.isCancelled, result == .failure(.workerCrashed) { throw .cancelled }
        return try result.get()
    }

    /// Whether a request was answered.
    private final class Answer: Sendable {
        private let hasCome = Mutex(false)
        var isThere: Bool { hasCome.withLock { $0 } }
        func came() { hasCome.withLock { $0 = true } }
    }

    private static func end(_ session: Session, unless answer: Answer, after grace: Duration) async {
        try? await Task.sleep(for: grace)
        guard !answer.isThere else { return }
        logger.error("The worker did not stop a cancelled job; ending it")
        session.channel.close()
    }

    /// A dead session already cancelled its jobs, so a failed cancel is only logged.
    private static func sendCancel(_ job: JobID, on channel: any WorkerChannel) async {
        do {
            _ = try await channel.send(.cancel(job))
        } catch {
            logger.debug("Cancel not delivered: \(error.logDescription, privacy: .public)")
        }
    }

    /// Opens are serialised by their own lock, so two first calls share one session; the transport's callbacks
    /// take only `state`, never this lock.
    private func currentSession() throws(JobError) -> Session {
        let (current, closed) = state.withLock { ($0.session, $0.closed) }
        if closed { throw .cancelled }
        if let current { return current }
        let opened: Result<Session, JobError> = opening.withLock { _ in
            let (current, closed) = state.withLock { ($0.session, $0.closed) }
            if closed { return .failure(.cancelled) }
            if let current { return .success(current) }
            let id = state.withLock { state in
                state.opened += 1
                return state.opened
            }
            return Result { () throws(JobError) -> Session in
                let channel = try transport.open(
                    onEvent: { [weak self] event in self?.route(event) }, onClosed: { [weak self] in self?.drop(id) })
                let session = Session(id: id, channel: channel)
                state.withLock { $0.session = session }
                return session
            }
        }
        return try opened.get()
    }

    /// Forgets session `id` if it is still the current one; `closing` also ends its channel, so a session that broke
    /// a reply does not stay connected beside the next one.
    private func drop(_ id: Int, closing channel: (any WorkerChannel)? = nil) {
        state.withLock { state in
            if state.session?.id == id { state.session = nil }
        }
        channel?.close()
    }

    private static func unexpected(_ step: String) -> JobError {
        .internalInvariant("The worker answered \(step) with another reply.")
    }
}
