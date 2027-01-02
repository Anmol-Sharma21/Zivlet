import Foundation

/// The Unicode forms a typed password is tried in, silently: as typed, then NFC, then NFD.
public enum PasswordForms {
    /// Calls `attempt` with the typed bytes, then each other Unicode form, until one is accepted. The extra forms
    /// are secrets of their own, wiped before this returns.
    public static func eachForm(
        of typed: JobSecret, _ attempt: (JobSecret) throws(JobError) -> Bool
    ) throws(JobError) {
        if try attempt(typed) { return }
        let others = otherForms(of: typed)
        defer { others.forEach { $0.wipe() } }
        for form in others where try attempt(form) { return }
    }

    /// NFC and NFD of a UTF-8 password, each once, without the form already typed.
    private static func otherForms(of typed: JobSecret) -> [JobSecret] {
        guard let text = typed.withBytes({ String(bytes: $0, encoding: .utf8) }) else { return [] }
        return PasswordRules.variants(text).dropFirst().map(JobSecret.init(utf8:))
    }
}
