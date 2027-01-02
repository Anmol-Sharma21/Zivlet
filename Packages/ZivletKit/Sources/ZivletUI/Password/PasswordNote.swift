import Foundation
import ZivletCore

/// A one-line note under the password fields: the PDF non-English-letters warning,
/// why an owner password is asked for, who can open a locked Office file, and what a locked ZIP still shows
/// and how weak an old one is.
public enum PasswordNote: Sendable, Hashable {
    case nonASCIIPDF
    case restrictionsNeedOwner
    /// The line of the tool that needs the owner password.
    case ownerReason(String)
    case officeRecipients
    case zipNamesVisible
    case zipWeak

    public var text: String {
        switch self {
        case .nonASCIIPDF: PasswordCopy.nonASCIIPDF
        case .restrictionsNeedOwner: PasswordCopy.restrictionsNeedOwner
        case .ownerReason(let line): line
        case .officeRecipients: PasswordCopy.officeRecipients
        case .zipNamesVisible: PasswordCopy.zipNamesVisible
        case .zipWeak: PasswordCopy.zipWeak
        }
    }

    public var symbol: String {
        switch self {
        case .nonASCIIPDF, .zipWeak: "exclamationmark.triangle"
        case .restrictionsNeedOwner, .ownerReason, .officeRecipients, .zipNamesVisible: "info.circle"
        }
    }
}

/// One field of the sheet, in the order shown.
public enum PasswordField: Sendable, Equatable, CaseIterable {
    case current, password, newPassword, confirm

    public var label: String {
        switch self {
        case .current: PasswordCopy.current
        case .password: PasswordCopy.password
        case .newPassword: PasswordCopy.newPassword
        case .confirm: PasswordCopy.confirm
        }
    }
}

/// The sheet's words.
public enum PasswordCopy {
    public static let password = "Password"
    public static let confirm = "Confirm"
    public static let current = "Current password"
    public static let newPassword = "New password"
    public static let show = "Show password"
    public static let hide = "Hide password"
    public static let suggest = "Suggest"
    public static let copy = "Copy"
    public static let typePassword = "Type a password"
    public static let typeCurrent = "Type the current password"
    public static let mismatch = "Passwords don't match"
    public static let tooLong = "Use \(PasswordRules.pdfByteLimit) bytes or fewer"
    public static let wrong = "That password didn't work."
    public static let wrongAnnouncement = "Wrong password"
    public static let noRecovery =
        "Zivlet can't recover forgotten passwords. Try the password again, or ask the person who sent the file."
    public static let nonASCIIPDF = "Preview on Mac can't open PDFs whose password uses non-English letters."
    public static let restrictionsNeedOwner = "This PDF has restrictions. Type its owner password to remove them."
    public static let officeRecipients = "Recipients need Office 2010+, Pages/Numbers/Keynote, or LibreOffice."
    // A ZIP's notes and its one choice.
    public static let weakZip = "Compatible with very old tools (weak)"
    public static let zipNamesVisible = "File names stay visible."
    public static let asciiOnly = "Use English letters, digits and symbols only"
    public static let zipWeak = "\(weakZip). \(asciiOnly)."
    // LOCK on any files.
    public static let lockAs = "As"
    public static let keepFormat = "Keep format"
    public static let asZip = "ZIP (AES-256)"
    public static let archives = "Archives"
    public static let oneArchive = "One archive"
    public static let onePerItem = "One per item"
    public static let changeSwitch = "Change password…"
    public static let retryTitle = "These didn't open:"
    // Lock's restrictions.
    public static let printing = "Printing"
    public static let printingChoices = ["None", "Low quality", "Full"]
    public static let allowCopying = "Allow copying"
    public static let allowEditing = "Allow editing"
    public static let ownerShownOnce = "Owner password — shown once"
    public static let notSecurity = "Restrictions are honoured by most apps but are not security."
    public static let copyOwner = "Copy owner password"

    public static func sameForAll(_ count: Int) -> String { "Use the same password for all \(count) files" }

    public static func strength(_ strength: PasswordRules.Strength) -> String {
        switch strength {
        case .weak: "Weak"
        case .fair: "Fair"
        case .strong: "Strong"
        }
    }
}
