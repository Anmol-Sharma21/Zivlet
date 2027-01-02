import Foundation
import ZivletCore

/// What LOCK on any files lets the person choose in the sheet.
public struct LockAnyOffer: Sendable, Equatable {
    /// Every item is a PDF, which can be locked as it is.
    public let keepFormat: Bool
    /// There are several items, so one archive or one per item.
    public let split: Bool

    public init(keepFormat: Bool = false, split: Bool = false) {
        self.keepFormat = keepFormat
        self.split = split
    }

    /// What the sheet opens with: PDFs keep their format, anything else goes into one archive.
    public var initial: LockAnyChoice { LockAnyChoice(keepsFormat: keepFormat) }

    /// `choice` without what was not offered.
    func allowed(_ choice: LockAnyChoice) -> LockAnyChoice {
        LockAnyChoice(keepsFormat: keepFormat && choice.keepsFormat, onePerItem: split && choice.onePerItem)
    }
}

/// What was chosen.
public struct LockAnyChoice: Sendable, Equatable {
    public let keepsFormat: Bool
    public let onePerItem: Bool

    public init(keepsFormat: Bool = false, onePerItem: Bool = false) {
        self.keepsFormat = keepsFormat
        self.onePerItem = onePerItem
    }

    func with(keepsFormat: Bool) -> LockAnyChoice { LockAnyChoice(keepsFormat: keepsFormat, onePerItem: onePerItem) }
    func with(onePerItem: Bool) -> LockAnyChoice { LockAnyChoice(keepsFormat: keepsFormat, onePerItem: onePerItem) }
}

/// LOCK on any files, decided without touching them.
public enum LockAnyPlanner {
    /// `isFolder` tells a folder named like a PDF from a PDF.
    public static func offer(for items: [URL], isFolder: (URL) -> Bool) -> LockAnyOffer {
        LockAnyOffer(
            keepFormat: items.allSatisfy { ProtectFamily(file: $0) == .pdf && !isFolder($0) }, split: items.count > 1)
    }

    /// The items of each archive.
    public static func archives(_ items: [URL], _ choice: LockAnyChoice) -> [[URL]] {
        choice.onePerItem ? items.map { [$0] } : [items]
    }
}
