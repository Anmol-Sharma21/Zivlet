import Foundation
import ZivletCore

/// Runs LOCK · UNLOCK's jobs for the sheet's batch logic: one job per file with that file's secrets, and
/// each file's final state when the batch ends. `ConversionService` is the real one; the secrets are wiped as each
/// job ends.
public protocol ProtectSubmitting: Sendable {
    func protect(_ files: [URL], spec: ProtectSpec, secrets: [URL: JobSecrets]) async -> [URL: JobState]
}
