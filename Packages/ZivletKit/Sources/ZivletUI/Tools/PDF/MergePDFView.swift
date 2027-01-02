import Accessibility
import AppKit
import SwiftUI
import ZivletNotch

/// The Merge PDFs window's content: the files in the order they are merged in. A row is dragged, or moved with its two
/// buttons, which the keyboard and VoiceOver reach.
struct MergePDFView: View {
    static let rowHeight: CGFloat = 36
    /// More rows than these scroll; half a row more is shown, so it is seen that the list goes on.
    static let rowsShown = 6

    let state: PDFToolState<MergePDFModel>
    /// The row being dragged, where it started, and how far the pointer went.
    @State private var drag: (id: Int, start: Int, distance: CGFloat)?

    private var model: MergePDFModel { state.model }

    var body: some View {
        VStack(alignment: .leading, spacing: IslandContentLook.Spacing.m) {
            if model.rows.count > Self.rowsShown {
                ScrollView { rows }
                    .frame(height: Self.rowHeight * (CGFloat(Self.rowsShown) + 0.5))
            } else {
                rows
            }
            PDFToolCaption(text: model.caption)
        }
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(Array(model.rows.enumerated()), id: \.element.id) { index, row in
                MergeRowView(
                    row: row, label: Self.rowLabel(model, at: index), isFirst: index == 0,
                    isLast: index == model.rows.count - 1,
                    moveUp: { move(index, to: index - 1) }, moveDown: { move(index, to: index + 1) }
                )
                .frame(height: Self.rowHeight)
                .background(DragRegion())
                .offset(y: offset(row.id, at: index))
                .zIndex(drag?.id == row.id ? 1 : 0)
                .gesture(reorder(row.id, at: index))
            }
        }
    }

    private func move(_ index: Int, to target: Int) {
        let id = model.rows[index].id
        withAnimation(.snappy(duration: 0.2)) { state.update { $0.moving(from: index, to: target) } }
        guard let now = model.rows.firstIndex(where: { $0.id == id }) else { return }
        AccessibilityNotification.Announcement(Self.rowLabel(model, at: now)).post()
    }

    private func reorder(_ id: Int, at index: Int) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { value in
                let start = drag?.id == id ? drag?.start ?? index : index
                drag = (id, start, value.translation.height)
                guard let now = model.rows.firstIndex(where: { $0.id == id }) else { return }
                let target = Self.target(from: start, dragged: value.translation.height, count: model.rows.count)
                guard target != now else { return }
                withAnimation(.snappy(duration: 0.2)) { state.update { $0.moving(from: now, to: target) } }
            }
            .onEnded { _ in withAnimation(.snappy(duration: 0.2)) { drag = nil } }
    }

    /// The dragged row stays under the pointer while its place in the list changes.
    private func offset(_ id: Int, at index: Int) -> CGFloat {
        guard let drag, drag.id == id else { return 0 }
        return drag.distance - CGFloat(index - drag.start) * Self.rowHeight
    }

    /// The place a row that started at `index` has after the pointer went `dragged` points down.
    static func target(from index: Int, dragged: CGFloat, count: Int) -> Int {
        min(max(index + Int((dragged / rowHeight).rounded()), 0), max(count - 1, 0))
    }

    /// "Report.pdf, 12 pages, 1 of 3", so the order is heard.
    static func rowLabel(_ model: MergePDFModel, at index: Int) -> String {
        let row = model.rows[index]
        return [row.name, row.detail, "\(index + 1) of \(model.rows.count)"].filter { !$0.isEmpty }
            .joined(separator: ", ")
    }

    static func moveLabel(_ name: String, up: Bool) -> String { "Move \(name) \(up ? "up" : "down")" }

    /// The VoiceOver labels of the controls in `model`, in order.
    static func controlLabels(_ model: MergePDFModel) -> [String] {
        model.rows.flatMap { [moveLabel($0.name, up: true), moveLabel($0.name, up: false)] }
    }
}

/// A file's name over its pages, a lock for a locked one, and its two buttons.
struct MergeRowView: View {
    let row: MergePDFModel.Row
    let label: String
    let isFirst: Bool
    let isLast: Bool
    let moveUp: () -> Void
    let moveDown: () -> Void

    var body: some View {
        HStack(spacing: IslandContentLook.Spacing.xs) {
            VStack(alignment: .leading, spacing: 0) {
                Text(row.name)
                    .font(IslandContentLook.TypeStyle.primary)
                    .foregroundStyle(IslandInk.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: IslandContentLook.Spacing.xs) {
                    if row.isLocked { Image(systemName: "lock.fill").imageScale(.small) }
                    Text(row.detail)
                }
                .font(IslandContentLook.TypeStyle.secondary)
                .foregroundStyle(IslandInk.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            Spacer(minLength: IslandContentLook.Spacing.s)
            button("chevron.up", up: true, isOff: isFirst, action: moveUp)
            button("chevron.down", up: false, isOff: isLast, action: moveDown)
        }
        .contentShape(Rectangle())
    }

    private func button(_ symbol: String, up: Bool, isOff: Bool, action: @escaping () -> Void) -> some View {
        CodeIconButton(symbol: symbol, title: MergePDFView.moveLabel(row.name, up: up), action: action)
            .disabled(isOff)
            .opacity(isOff ? 0.3 : 1)
    }
}

/// Keeps a drag that starts here from moving the window, which moves with its background (`ToolWindow`).
struct DragRegion: NSViewRepresentable {
    final class Region: NSView {
        override var mouseDownCanMoveWindow: Bool { false }
    }

    func makeNSView(context: Context) -> Region { Region() }
    func updateNSView(_ view: Region, context: Context) {}
}
