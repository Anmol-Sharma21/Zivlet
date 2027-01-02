import ZivletCore
import ZivletRuntime

/// What a job that ended needs typed before it can run again. `input` counts the job's files from 0.
enum PDFLockNeed: Equatable {
    /// The password that opens the file.
    case password(input: Int)
    /// The file opens, and its permissions do not allow what the job does; its owner password does.
    case owner(reason: String, input: Int)

    var input: Int {
        switch self {
        case .password(let input), .owner(_, let input): input
        }
    }
}

/// Reads a finished job's state for the sheets of a locked drop. Any end that is not about a password is
/// the job's own.
enum PDFLockClassifier {
    static func need(after state: JobState) -> PDFLockNeed? {
        guard case .failed(let error) = state, let input = error.inputToUnlock else { return nil }
        guard case .permissionNeeded(let permission, _) = error else { return .password(input: input) }
        return .owner(reason: reason(permission), input: input)
    }

    /// The sheet's line, for the person who asked for the tool and not for the restriction's name.
    static func reason(_ permission: PDFPermissionNeed) -> String {
        switch permission {
        case .allPermissions: "This PDF doesn't allow its pages to be combined. Enter its owner password to merge it."
        case .assemble: "This PDF doesn't allow its pages to be taken apart. Enter its owner password to split it."
        case .extract: "This PDF doesn't allow copying. Enter its owner password to convert it."
        }
    }
}
