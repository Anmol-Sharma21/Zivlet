import SwiftUI
import ZivletCore
import ZivletNotch

/// How LOCK locks any files: PDFs as they are or in a ZIP, several items in one archive or one each. A
/// choice that has one answer is not shown.
struct LockAnySection: View {
    let state: PasswordSheetState
    let choice: LockAnyChoice

    var body: some View {
        VStack(alignment: .leading, spacing: IslandContentLook.Spacing.s) {
            if state.model.offer?.keepFormat == true {
                row(
                    PasswordCopy.lockAs,
                    [(value: true, label: PasswordCopy.keepFormat), (value: false, label: PasswordCopy.asZip)],
                    Binding(get: { choice.keepsFormat }, set: { state.setLockAny(choice.with(keepsFormat: $0)) }))
            } else {
                caption("\(PasswordCopy.lockAs) \(PasswordCopy.asZip)")
            }
            if state.model.offersSplit {
                row(
                    PasswordCopy.archives,
                    [(value: false, label: PasswordCopy.oneArchive), (value: true, label: PasswordCopy.onePerItem)],
                    Binding(get: { choice.onePerItem }, set: { state.setLockAny(choice.with(onePerItem: $0)) }))
            }
        }
    }

    private func row(_ title: String, _ choices: [(value: Bool, label: String)], _ selection: Binding<Bool>)
        -> some View
    {
        VStack(alignment: .leading, spacing: IslandContentLook.Spacing.xs) {
            caption(title).accessibilityHidden(true)  // the choice's own title carries it
            PasswordSegmentedChoice(title: title, choices: choices, selection: selection)
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(IslandContentLook.TypeStyle.secondary).foregroundStyle(IslandInk.primary)
    }
}
