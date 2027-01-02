import ZivletEngineKit
import ZivletIPC

extension ProtectInspection {
    /// An Office file has no restrictions beside its password, so a locked one always needs it.
    public init(_ inspection: OfficeInspection) {
        switch inspection {
        case .read(.plain): self = .plain
        case .read(.agile), .read(.standard): self = .locked(restrictionsOnly: false)
        case .refused(let error): self = .refused(error)
        }
    }
}
