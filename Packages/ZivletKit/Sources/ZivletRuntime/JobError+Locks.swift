import ZivletCore

extension JobError {
    /// Which of its job's files, counted from 0, has to be unlocked before the job can run again; nil when the error is
    /// not about a password.
    public var inputToUnlock: Int? {
        switch self {
        case .wrongPassword, .passwordRequired: 0
        case .wrongPasswordForInput(let input), .permissionNeeded(_, let input): input
        default: nil
        }
    }
}
