import SwiftUI
import ZivletNotch

/// The Split PDF window's content: the four ways to share the pages out, each with what it needs beside it, and how
/// many files come of it.
struct SplitPDFView: View {
    static let title = "How to split"
    static let stepLabel = "Pages in each file"
    static let rangesLabel = "Pages to keep"
    /// The stepper's height, so the rows do not shift when it comes.
    static let rowHeight: CGFloat = 20
    static let rangesPrompt = "1-3, 7, 10-end"

    let state: PDFToolState<SplitPDFModel>
    @FocusState private var rangesHaveKeyboard: Bool
    @Environment(\.toolWindowSubmit) private var submit

    private var model: SplitPDFModel { state.model }

    var body: some View {
        VStack(alignment: .leading, spacing: IslandContentLook.Spacing.m) {
            VStack(alignment: .leading, spacing: IslandContentLook.Spacing.xs) {
                ForEach(SplitOptions.Kind.allCases, id: \.self) { kind in
                    HStack(spacing: IslandContentLook.Spacing.s) {
                        PDFToolChoice(label: Self.label(kind, n: model.n), isSelected: model.kind == kind) {
                            state.update { $0.choosing(kind) }
                        }
                        Spacer(minLength: 0)
                        if kind == .everyN, model.kind == kind { stepper }
                    }
                    .frame(minHeight: Self.rowHeight)
                    if kind == .ranges, model.kind == kind { ranges }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Self.title)
            if let caption = model.caption { PDFToolCaption(text: caption) }
        }
        .onAppear { rangesHaveKeyboard = model.kind == .ranges }
        .onChange(of: model.kind) { _, kind in rangesHaveKeyboard = kind == .ranges }
    }

    private var stepper: some View {
        Stepper(
            Self.stepLabel, value: Binding(get: { model.n }, set: { n in state.update { $0.stepping(to: n) } }),
            in: model.stepRange
        )
        .labelsHidden()
        .controlSize(.small)
        .accessibilityLabel(Self.stepLabel)
        .accessibilityValue("\(model.n)")
    }

    private var ranges: some View {
        TextField(
            Self.rangesLabel,
            text: Binding(get: { model.ranges }, set: { text in state.update { $0.typing(text) } }),
            prompt: Text(Self.rangesPrompt)
        )
        .textFieldStyle(.roundedBorder)
        .font(IslandContentLook.TypeStyle.secondary)
        .autocorrectionDisabled()
        .focused($rangesHaveKeyboard)
        .onSubmit { submit() }
        .accessibilityLabel(Self.rangesLabel)
    }

    static func label(_ kind: SplitOptions.Kind, n: Int) -> String {
        switch kind {
        case .everyPage: "Every page"
        case .everyN: "Every \(n) pages"
        case .ranges: "Page ranges"
        case .oddEven: "Odd and even pages"
        }
    }

    /// The VoiceOver labels of the controls in `model`, in order.
    static func controlLabels(_ model: SplitPDFModel) -> [String] {
        SplitOptions.Kind.allCases.flatMap { kind -> [String] in
            let extra: [String] =
                switch kind {
                case .everyN where model.kind == kind: [stepLabel]
                case .ranges where model.kind == kind: [rangesLabel]
                default: []
                }
            return [label(kind, n: model.n)] + extra
        }
    }
}

/// One choice of several, in the island's white: a circle, filled with a dot when it is the one.
struct PDFToolChoice: View {
    let label: String
    let isSelected: Bool
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            HStack(spacing: IslandContentLook.Spacing.s) {
                Image(systemName: isSelected ? "circle.inset.filled" : "circle").accessibilityHidden(true)
                Text(label).font(IslandContentLook.TypeStyle.secondary)
            }
            .foregroundStyle(IslandInk.primary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
