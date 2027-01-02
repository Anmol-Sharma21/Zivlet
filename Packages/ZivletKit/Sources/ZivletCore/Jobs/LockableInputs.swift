/// The inputs that can be locked and that a job other than LOCK · UNLOCK may ask a password for.
public enum LockableInputs {
    /// Formats whose conversions accept an input password.
    public static let conversion: Set<FormatID> = [.pdf, .zip]
}
