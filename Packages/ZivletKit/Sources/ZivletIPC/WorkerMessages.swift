import EngineVision
import Foundation
import ZivletCore
import ZivletEngineKit

/// What the app asks the worker. A job step is one request whose reply comes when the step ends;
/// progress and spawned PIDs travel as `WorkerEvent`s on the same session; cancel is a request of its own.
/// Files travel as absolute paths, checked by `WorkerRequestValidator` in the worker.
public enum WorkerRequest: Codable, Sendable, Equatable {
    case ping
    case capabilities
    /// A protect job's steps carry its passwords; every other job's carry none.
    case prepare(JobRequest, JobWorkspace, secrets: WireSecrets? = nil)
    case execute(JobID, ExecutionPlan, outputByteLimit: Int64?, secrets: WireSecrets? = nil)
    case verify(StagedOutput, ExecutionPlan, secrets: WireSecrets? = nil)
    case cancel(JobID)
    /// Copy Text: every Vision call runs here, never in the app.
    /// `secrets` opens a locked PDF among the inputs.
    case recognizeText(TextJob, secrets: WireSecrets? = nil)
    /// The languages this Mac's Vision reads.
    case textCapabilities
    /// The one-time warm-up in the production configuration, under its own job id so a cancel or the end
    /// of the session stops it.
    case warmUpText(JobID, [LanguageTag])
    /// Read QR: barcode detection runs here too, never in the app.
    case readCodes(CodeJob, secrets: WireSecrets? = nil)
    /// Pre-flight of dropped PDFs, without a password: LOCK · UNLOCK picks its mode from the answer.
    case inspectPDFs([URL])
    /// The same for Word, Excel and PowerPoint files.
    case inspectOffice([URL])
    /// The same for dropped ZIPs.
    case inspectArchives([URL])
    /// LOCK on any files: one new ZIP of files and folders, checked before the reply; its one password is the new
    /// one.
    case createArchive(ArchiveCreateJob, JobWorkspace, outputByteLimit: Int64?, secrets: WireSecrets? = nil)
    #if DEBUG
        /// The smoke run's real crash: the worker SIGKILLs itself, so no crash report is written.
        case selfKillForTesting(afterMilliseconds: Int)
        /// The smoke run's short idle exit; launchd starts the worker, so no launch argument can reach it.
        case setIdleForTesting(seconds: Int)
        /// The smoke run's hostile worker: tries what a taken-over one would.
        case probeConfinementForTesting(ConfinementProbe)
    #endif
}

extension WorkerRequest {
    /// The passwords this request carries, if any.
    public var secrets: WireSecrets? {
        switch self {
        case .prepare(_, _, let secrets), .execute(_, _, _, let secrets), .verify(_, _, let secrets),
            .recognizeText(_, let secrets), .readCodes(_, let secrets), .createArchive(_, _, _, let secrets):
            secrets
        default: nil
        }
    }
}

/// One dropped PDF's pre-flight, or why it could not be read.
public enum PDFInspection: Codable, Sendable, Equatable {
    case read(PDFPreflight)
    case refused(JobError)
}

/// How one dropped Office file is protected, or why it could not be read.
public enum OfficeInspection: Codable, Sendable, Equatable {
    case read(OfficeProtection)
    case refused(JobError)
}

/// The worker's answer to one request.
public enum WorkerReply: Codable, Sendable, Equatable {
    case pong(pid: Int32, osBuild: String)
    case capabilities(WorkerCapabilities)
    case planned(ExecutionPlan)
    case staged(StagedOutput)
    case verified
    case failed(JobError)
    /// Cancel, the warm-up and the DEBUG requests: received or done, nothing to return.
    case accepted
    case text(RecognizedText)
    case textFailed(TextError)
    case textCapabilities(VisionCapabilities)
    /// Each file's codes, or why it was not read.
    case codes([FileCodes])
    case codesFailed(CodeError)
    /// One answer per inspected file, in the order asked.
    case inspected([PDFInspection])
    case inspectedOffice([OfficeInspection])
    case inspectedArchives([ArchiveInspection])
    #if DEBUG
        case probed(ConfinementReport)
    #endif
}

/// What the worker reports while a step runs.
public enum WorkerEvent: Codable, Sendable, Equatable {
    case progress(JobID, JobProgress)
    case spawned(JobID, Int32)

    public var job: JobID {
        switch self {
        case .progress(let job, _), .spawned(let job, _): job
        }
    }
}

/// One route an engine handles and whether it can run on this Mac.
public struct RouteCapability: Codable, Sendable, Equatable {
    public let pair: ConversionPair
    public let availability: RouteAvailability

    public init(pair: ConversionPair, availability: RouteAvailability) {
        self.pair = pair
        self.availability = availability
    }
}

/// One hosted engine and every catalog route it handles, so the app answers `handles` and `availability` locally.
public struct EngineCapability: Codable, Sendable, Equatable {
    public let id: EngineID
    public let routes: [RouteCapability]

    public init(id: EngineID, routes: [RouteCapability]) {
        self.id = id
        self.routes = routes
    }

    public func handles(_ pair: ConversionPair) -> Bool { routes.contains { $0.pair == pair } }

    /// A route the engine does not handle is unavailable with nothing named.
    public func availability(of pair: ConversionPair) -> RouteAvailability {
        routes.first { $0.pair == pair }?.availability ?? .unavailable([])
    }
}

/// The engines a worker hosts.
public struct WorkerCapabilities: Codable, Sendable, Equatable {
    public let engines: [EngineCapability]

    public init(engines: [EngineCapability]) {
        self.engines = engines
    }

    public func engine(_ id: EngineID) -> EngineCapability? { engines.first { $0.id == id } }
}
