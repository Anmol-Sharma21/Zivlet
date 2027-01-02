import SwiftUI
import ZivletNotch

/// The Compress PDF window's content: the levels, or the size to fit under in their place, and what the choice does
/// to these files.
struct CompressPDFView: View {
    static let levelTitle = "How much to compress"
    static let fitLabel = "Fit under a size"
    static let sizeLabel = "Size in MB"
    static let sizeWidth: CGFloat = 64

    let state: PDFToolState<CompressPDFModel>
    @FocusState private var sizeHasKeyboard: Bool
    @Environment(\.toolWindowSubmit) private var submit

    private var model: CompressPDFModel { state.model }

    var body: some View {
        VStack(alignment: .leading, spacing: IslandContentLook.Spacing.m) {
            if !model.fitsUnder {
                PasswordSegmentedChoice(
                    title: Self.levelTitle, choices: CompressOptions.Level.allCases.map { ($0, $0.label) },
                    selection: Binding(get: { model.level }, set: { level in state.update { $0.choosing(level) } }))
            }
            HStack(spacing: IslandContentLook.Spacing.s) {
                Toggle(
                    Self.fitLabel,
                    isOn: Binding(get: { model.fitsUnder }, set: { isOn in state.update { $0.fitting(isOn) } })
                )
                .toggleStyle(PasswordCheckboxStyle())
                Spacer(minLength: 0)
                if model.fitsUnder { size }
            }
            if !model.captions.isEmpty {
                VStack(alignment: .leading, spacing: IslandContentLook.Spacing.xs) {
                    ForEach(model.captions, id: \.self) { PDFToolCaption(text: $0) }
                }
            }
        }
        .onChange(of: model.fitsUnder) { _, isOn in sizeHasKeyboard = isOn }
    }

    private var size: some View {
        HStack(spacing: IslandContentLook.Spacing.xs) {
            TextField(
                Self.sizeLabel, text: Binding(get: { model.fitText }, set: { text in state.update { $0.typing(text) } })
            )
            .textFieldStyle(.roundedBorder)
            .font(IslandContentLook.TypeStyle.secondary)
            .multilineTextAlignment(.trailing)
            .frame(width: Self.sizeWidth)
            .focused($sizeHasKeyboard)
            .onSubmit { submit() }
            .accessibilityLabel(Self.sizeLabel)
            Text("MB")
                .font(IslandContentLook.TypeStyle.secondary)
                .foregroundStyle(IslandInk.primary)
                .accessibilityHidden(true)  // the field's own label says it
        }
    }

    /// The VoiceOver labels of the controls in `model`, in order.
    static func controlLabels(_ model: CompressPDFModel) -> [String] {
        model.fitsUnder ? [fitLabel, sizeLabel] : CompressOptions.Level.allCases.map(\.label) + [fitLabel]
    }
}

/// A sentence under a PDF tool's controls.
struct PDFToolCaption: View {
    let text: String

    var body: some View {
        Text(text)
            .font(IslandContentLook.TypeStyle.secondary)
            .foregroundStyle(IslandInk.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
