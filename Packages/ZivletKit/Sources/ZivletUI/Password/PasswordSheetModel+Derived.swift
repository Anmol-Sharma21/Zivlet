import Foundation
import ZivletCore

/// What the sheet shows, derived from its state.
extension PasswordSheetModel {
    public var fileLine: String { ToolWindowModel.fileLine(names: files) }

    public var fields: [PasswordField] {
        switch mode {
        case .lock: [.password, .confirm]
        case .unlock, .ownerNeeded, .open: [.password]
        case .change: [.current, .newPassword, .confirm]
        }
    }

    /// The words on Apply, and why it is off.
    public var apply: ApplyState {
        guard let reason = disabledReason.flatMap(DisabledReason.init) else { return .enabled(label: applyLabel) }
        return .disabled(label: applyLabel, reason: reason)
    }

    /// The strength word's value while a new password is typed (Lock and Change only).
    public var strength: PasswordRules.Strength? {
        setsPassword && facts.hasPassword ? facts.strength : nil
    }

    /// The notes under the fields: the owner password's reason, the PDF warning for a new non-ASCII password, who can
    /// open an Office file with a new one, and what a locked ZIP does not hide.
    public var notes: [PasswordNote] {
        let owner: [PasswordNote] =
            mode == .ownerNeeded ? [reason.map(PasswordNote.ownerReason) ?? .restrictionsNeedOwner] : []
        let ascii: [PasswordNote] = setsPassword && families.contains(.pdf) && !facts.isASCII ? [.nonASCIIPDF] : []
        let office: [PasswordNote] = setsPassword && families.contains(.office) ? [.officeRecipients] : []
        let names: [PasswordNote] = setsPassword && families.contains(.zip) ? [.zipNamesVisible] : []
        return owner + ascii + office + names + (isWeak ? [.zipWeak] : [])
    }

    /// The line under a wrong password, and what VoiceOver says when it happens.
    public var errorLine: String? { failure == nil ? nil : PasswordCopy.wrong }
    public var announcement: String? { failure == nil ? nil : PasswordCopy.wrongAnnouncement }

    /// The footer, where a file's password is asked for.
    public var footer: String? { asksForFilePassword ? PasswordCopy.noRecovery : nil }

    public var sameForAllLabel: String? {
        files.count > 1 && offer == nil ? PasswordCopy.sameForAll(files.count) : nil
    }
    /// Unlock may turn into Change, but not in the second sheet, which only retries the files that failed.
    public var changeSwitchLabel: String? { mode == .unlock && retryList.isEmpty ? PasswordCopy.changeSwitch : nil }

    /// Change's three fields carry their names above them: once typed, the placeholders are gone and three rows of
    /// dots would look alike.
    public var labelsFields: Bool { mode == .change }
    public var retryTitle: String? { retryList.isEmpty ? nil : PasswordCopy.retryTitle }

    /// The shell's header and Apply.
    public var window: ToolWindowModel {
        ToolWindowModel(symbol: symbol, title: title, fileLine: fileLine, apply: apply)
    }

    /// The fields that hold the new password, which Suggest fills and reveals (never Change's current password).
    public var newPasswordFields: Set<PasswordField> {
        switch mode {
        case .lock: [.password, .confirm]
        case .change: [.newPassword, .confirm]
        case .unlock, .ownerNeeded, .open: []
        }
    }

    /// A new password is being set (Lock, Change).
    public var setsPassword: Bool { mode == .lock || mode == .change }
    /// Only Lock offers printing, copying and editing restrictions, and only PDFs can hold them.
    public var offersRestrictions: Bool { mode == .lock && families == [.pdf] }
    /// The old ZIP encryption, when a new password is set and every file is a ZIP; never for a new ZIP.
    public var offersWeakZip: Bool { setsPassword && families == [.zip] && offer == nil }
    /// One archive or one per item: for several items that go into ZIPs.
    public var offersSplit: Bool { offer?.split == true && lockAny?.keepsFormat == false }
    public var weakZipLabel: String? { offersWeakZip ? PasswordCopy.weakZip : nil }
    private var asksForFilePassword: Bool { mode == .unlock || mode == .ownerNeeded || mode == .open }

    private var disabledReason: String? {
        if mode == .change, !facts.hasCurrent { return PasswordCopy.typeCurrent }
        guard facts.hasPassword else { return PasswordCopy.typePassword }
        guard setsPassword else { return nil }
        guard facts.fitsPDF else { return PasswordCopy.tooLong }
        guard facts.isASCII || !isWeak else { return PasswordCopy.asciiOnly }
        return facts.matches ? nil : PasswordCopy.mismatch
    }

    private var applyLabel: String {
        switch mode {
        case .lock: "Lock"
        case .unlock: "Unlock"
        // A tool opens the file and leaves its restrictions as they are.
        case .ownerNeeded: reason == nil ? "Unlock" : "Open"
        case .change: "Change"
        case .open: "Open"
        }
    }

    private var title: String {
        mode == .change ? "Change password" : applyLabel
    }

    private var symbol: String {
        switch mode {
        case .lock: "lock"
        case .unlock, .ownerNeeded, .open: "lock.open"
        case .change: "lock.rotation"
        }
    }
}
