import Foundation
import ZivletCore

/// What the sheet asks for: a new password (Lock), the file's password (Unlock), the current and a new one (Change),
/// the owner password of a file with restrictions, or a locked file's password only so another
/// tool can read it (Open: Copy Text and Read QR, which never change the file).
public enum PasswordMode: Sendable, Equatable {
    case lock, unlock, change, ownerNeeded, open
}

/// A wrong password: each attempt shakes the field once, with no limit and no delay.
public enum PasswordFailure: Sendable, Equatable {
    case wrong(attempt: Int)
}

/// The text in the fields, handed to the model only to be judged; the model keeps facts about it, never the text.
/// In Change, `password` is the new password.
public struct PasswordEntry: Sendable {
    public let password: String
    public let confirm: String
    public let current: String

    public init(password: String = "", confirm: String = "", current: String = "") {
        self.password = password
        self.confirm = confirm
        self.current = current
    }
}

/// Facts about the typed text that the sheet shows: no text, no length.
struct PasswordFacts: Sendable, Equatable {
    let hasPassword: Bool
    let hasCurrent: Bool
    let matches: Bool
    let fitsPDF: Bool
    let isASCII: Bool
    let strength: PasswordRules.Strength

    static let empty = PasswordFacts(PasswordEntry())

    init(_ entry: PasswordEntry) {
        hasPassword = !entry.password.isEmpty
        hasCurrent = !entry.current.isEmpty
        matches = PasswordRules.matches(entry.password, entry.confirm)
        fitsPDF = PasswordRules.fitsPDF(entry.password)
        isASCII = PasswordRules.isASCII(entry.password)
        strength = PasswordRules.strength(entry.password)
    }
}

/// The password sheet's state, a value: every edit returns a new one. It drives the tool
/// window's shell (`window`) and the sheet's own content; the view owns the typed text and hands a `JobSecret` to the
/// job when Apply is pressed.
public struct PasswordSheetModel: Sendable, Equatable {
    public let mode: PasswordMode
    public let files: [String]
    /// The kinds of file listed: restrictions are for PDFs alone, the Preview note for a PDF among them.
    public let families: Set<ProtectFamily>
    /// Why a tool needs the owner password (the owner-needed sheet only).
    public let reason: String?
    public let sameForAll: Bool
    /// For LOCK on any files: what can be chosen, and what is.
    public let offer: LockAnyOffer?
    public let lockAny: LockAnyChoice?
    /// Lock a ZIP the old way, for tools that know nothing better.
    public let isWeak: Bool
    /// The fields shown as plain text; each has its own eye (no reveal shows another field's password).
    public let revealed: Set<PasswordField>
    public let failure: PasswordFailure?
    public let retryList: [String]
    let facts: PasswordFacts

    public init(
        mode: PasswordMode, files: [String], families: Set<ProtectFamily> = [.pdf], reason: String? = nil,
        lockAny: LockAnyOffer? = nil
    ) {
        self.init(
            mode: mode, files: files, families: lockAny.map { Self.families($0.initial) } ?? families, reason: reason,
            offer: lockAny, lockAny: lockAny?.initial, sameForAll: files.count > 1, isWeak: false, revealed: [],
            failure: nil, retryList: [], facts: .empty)
    }

    private init(
        mode: PasswordMode, files: [String], families: Set<ProtectFamily>, reason: String?, offer: LockAnyOffer?,
        lockAny: LockAnyChoice?, sameForAll: Bool, isWeak: Bool, revealed: Set<PasswordField>,
        failure: PasswordFailure?, retryList: [String], facts: PasswordFacts
    ) {
        self.mode = mode
        self.files = files
        self.families = families
        self.reason = reason
        self.offer = offer
        self.lockAny = lockAny
        self.sameForAll = sameForAll
        self.isWeak = isWeak
        self.revealed = revealed
        self.failure = failure
        self.retryList = retryList
        self.facts = facts
    }

    /// Any files go into a ZIP, or are PDFs that stay PDFs.
    private static func families(_ choice: LockAnyChoice) -> Set<ProtectFamily> {
        choice.keepsFormat ? [.pdf] : [.zip]
    }

    private func copy(
        mode: PasswordMode? = nil, families: Set<ProtectFamily>? = nil, lockAny: LockAnyChoice? = nil,
        sameForAll: Bool? = nil, isWeak: Bool? = nil,
        revealed: Set<PasswordField>? = nil,
        failure: PasswordFailure?? = nil, facts: PasswordFacts? = nil
    ) -> PasswordSheetModel {
        PasswordSheetModel(
            mode: mode ?? self.mode, files: files, families: families ?? self.families, reason: reason, offer: offer,
            lockAny: lockAny ?? self.lockAny, sameForAll: sameForAll ?? self.sameForAll,
            isWeak: isWeak ?? self.isWeak, revealed: revealed ?? self.revealed, failure: failure ?? self.failure,
            retryList: retryList,
            facts: facts ?? self.facts)
    }

    // MARK: Edits

    public func entered(_ entry: PasswordEntry) -> PasswordSheetModel { copy(facts: PasswordFacts(entry)) }
    public func with(sameForAll: Bool) -> PasswordSheetModel { copy(sameForAll: sameForAll) }
    public func with(isWeak: Bool) -> PasswordSheetModel { copy(isWeak: offersWeakZip && isWeak) }
    /// Another way to lock any files; what was not offered stays off.
    public func with(lockAny choice: LockAnyChoice) -> PasswordSheetModel {
        guard let allowed = offer?.allowed(choice) else { return self }
        return copy(families: Self.families(allowed), lockAny: allowed)
    }
    /// `fields` shown as plain text (`on`) or hidden again; the other fields stay as they are.
    public func revealing(_ fields: Set<PasswordField>, _ on: Bool) -> PasswordSheetModel {
        copy(revealed: on ? revealed.union(fields) : revealed.subtracting(fields))
    }

    public func isRevealed(_ field: PasswordField) -> Bool { revealed.contains(field) }

    /// One more wrong attempt: one more shake.
    public func wrongAttempt() -> PasswordSheetModel {
        let attempt: Int
        if case .wrong(let count) = failure { attempt = count + 1 } else { attempt = 1 }
        return copy(failure: .wrong(attempt: attempt))
    }

    /// The same window as Change: Current, New and Confirm, with the fields empty again.
    public func switchedToChange() -> PasswordSheetModel {
        copy(mode: .change, isWeak: false, revealed: [], failure: .some(nil), facts: .empty)
    }

    /// The second sheet: only the files that did not open, fields empty, no failure yet.
    public func retry(names: [String]) -> PasswordSheetModel {
        PasswordSheetModel(
            mode: mode, files: names, families: families, reason: reason, offer: offer, lockAny: lockAny,
            sameForAll: names.count > 1, isWeak: isWeak, revealed: [], failure: nil, retryList: names, facts: .empty)
    }
}
