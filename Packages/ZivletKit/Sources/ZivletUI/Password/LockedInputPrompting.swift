import CoreGraphics
import Foundation
import ZivletCore

/// What one run of a locked file's job with a password gave: its result, the file still locked (the password did not
/// open it), or an error that is not about the password (a cancel, a dead worker, a damaged file).
public enum LockedAttempt<Value, Failure: Error> {
    case opened(Value)
    case stillLocked
    /// The file opened, and does not allow what the job does without its owner password.
    case ownerNeeded(reason: String)
    case failed(Failure)
}

/// How asking for one locked file ended.
public enum LockedOutcome<Value, Failure: Error> {
    case opened(Value)
    /// The person cancelled the sheet: the file stays locked.
    case skipped
    /// No sheet could open, because another tool's window is open.
    case unavailable
    /// The job was cancelled while it asked.
    case cancelled
    case failed(Failure)

    /// Nothing more is asked after this one: the job was cancelled, or no sheet can open.
    var endsTheAsking: Bool {
        switch self {
        case .cancelled, .unavailable: true
        case .opened, .skipped, .failed: false
        }
    }
}

extension LockedOutcome: Equatable where Value: Equatable, Failure: Equatable {}

/// A locked PDF in Copy Text or Read QR: one Open sheet per locked file, near the
/// working line, which asks for the file's password only (no Change: these tools never change the file); each
/// password runs that file's own job, which carries it to the worker and wipes it when it ends. A password that does
/// not open the file (the job still says locked) brings the second sheet, which shakes, with no attempt limit; Cancel
/// skips the file. Any other error ends the asking for that file and is reported as itself, never as a wrong password;
/// a job cancelled meanwhile asks nothing more. A file that opens and does not allow what the job does brings the owner
/// sheet with the job's reason.
@MainActor
public enum LockedInputPrompting {
    /// `triesFirst` runs the job once without a password, for a file that opens without one and may still refuse.
    public static func unlock<Value, Failure: Error>(
        _ file: URL, prompter: any PasswordPrompting, near point: CGPoint?, triesFirst: Bool = false,
        attempt: (JobSecrets) async -> LockedAttempt<Value, Failure>
    ) async -> LockedOutcome<Value, Failure> {
        let name = file.lastPathComponent
        var request = PasswordRequest(mode: .open, files: [name], near: point)
        var hasAsked = !triesFirst
        var answer = triesFirst ? .secrets(JobSecrets(), sameForAll: false) : await prompter.ask(request)
        while case .secrets(let secrets, _, _, _, _) = answer {
            switch await attempt(secrets.forInput) {
            case .opened(let value): return .opened(value)
            case .failed(let error): return .failed(error)
            case .stillLocked: break
            case .ownerNeeded(let reason):
                // The same answer in the owner sheet was the wrong password.
                hasAsked = hasAsked && request.mode == .ownerNeeded
                request = PasswordRequest(mode: .ownerNeeded, files: [name], near: point, reason: reason)
            }
            if Task.isCancelled { return .cancelled }
            answer = hasAsked ? await prompter.retry(request, failed: [name]) : await prompter.ask(request)
            hasAsked = true
        }
        return answer == .unavailable ? .unavailable : .skipped
    }

    /// Each locked file in turn, in drop order; the outcomes line up with `files`. Once one ends the asking, the files
    /// after it are skipped without a sheet; one of `tryingFirst` still runs, for it may not need one.
    public static func unlockEach<Value, Failure: Error>(
        _ files: [URL], tryingFirst: Set<URL> = [], prompter: any PasswordPrompting, near point: CGPoint?,
        attempt: (URL, JobSecrets) async -> LockedAttempt<Value, Failure>
    ) async -> [LockedOutcome<Value, Failure>] {
        var outcomes: [LockedOutcome<Value, Failure>] = []
        for file in files {
            let triesFirst = tryingFirst.contains(file)
            if Task.isCancelled {
                outcomes.append(.cancelled)
            } else if !outcomes.contains(where: \.endsTheAsking) {
                outcomes.append(
                    await unlock(file, prompter: prompter, near: point, triesFirst: triesFirst) {
                        await attempt(file, $0)
                    })
            } else {
                outcomes.append(triesFirst ? await withoutSheet(file, attempt) : .skipped)
            }
        }
        return outcomes
    }

    private static func withoutSheet<Value, Failure: Error>(
        _ file: URL, _ attempt: (URL, JobSecrets) async -> LockedAttempt<Value, Failure>
    ) async -> LockedOutcome<Value, Failure> {
        switch await attempt(file, JobSecrets()) {
        case .opened(let value): .opened(value)
        case .failed(let error): .failed(error)
        case .stillLocked, .ownerNeeded: .skipped
        }
    }
}

extension JobSecrets {
    /// The password typed in either sheet, in the role that opens a job's input; a conversion takes no other.
    var forInput: JobSecrets { JobSecrets(input: input ?? owner) }
}
