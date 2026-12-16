import AppKit
import SwiftUI

/// One row of a ChoiceMenu: a choice, a line that only says something
/// (`enabled: false`), or a divider.
struct MenuChoice: Identifiable {
    var id: String
    var title: String
    /// A second, smaller line under the title.
    var detail: String? = nil
    /// The one in effect: a blue check.
    var checked = false
    /// A dot before the title in this colour (a mode's colour).
    var dot: Color? = nil
    var enabled = true
    var isDivider = false
    var action: () -> Void = {}

    static func divider(_ id: String) -> MenuChoice { MenuChoice(id: id, title: "", enabled: false, isDivider: true) }
}

/// The composer's menus (mode, model, Remote Control) in Rap's own panel,
/// as the project dropdown draws its rows, opening upward over the
/// transcript and kept inside the window. ↑↓ and Return choose; Esc or a
/// click elsewhere closes it.
struct ChoiceMenuButton<Label: View>: View {
    var title: String? = nil
    /// A key, beside the title (⇧⇥ for the mode).
    var hint: String? = nil
    let width: CGFloat
    /// Made when the menu opens, so it shows the current state.
    let choices: () -> [MenuChoice]
    @ViewBuilder let label: () -> Label

    @State private var key = UUID()
    @State private var anchor = AnchorRef()
    @State private var open = false

    var body: some View {
        Button(action: toggle) { label() }
            .buttonStyle(.plain)
            .background(open ? Theme.activeTab : .clear, in: RoundedRectangle(cornerRadius: Theme.controlRadius))
            .background(AnchorView(ref: anchor))
    }

    private func toggle() {
        let panel = FloatingPanel.shared
        // A click on the control while its menu is open closes it (the
        // click itself may already have).
        if panel.owner == AnyHashable(key) { panel.close(); return }
        if panel.justClosed(by: key) { return }
        guard let view = anchor.view, let window = view.window else { return }
        let rect = view.convert(view.bounds, to: nil)
        // Room above the control, under the title bar.
        let room = window.frame.height - Theme.titleBarHeight - rect.maxY - 20
        let menu = ChoiceMenu(title: title, hint: hint, choices: choices(), maxHeight: max(120, room))
        panel.show(menu, in: window, above: rect, width: width, owner: key) { open = false }
        open = true
    }
}

final class AnchorRef { weak var view: NSView? }

/// The control's own NSView, to place the menu against it.
private struct AnchorView: NSViewRepresentable {
    let ref: AnchorRef
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        ref.view = v
        return v
    }
    func updateNSView(_ v: NSView, context: Context) { ref.view = v }
}

struct ChoiceMenu: View {
    var title: String?
    var hint: String?
    let choices: [MenuChoice]
    var maxHeight: CGFloat

    @State private var highlighted: String?
    @FocusState private var focused: Bool

    private static let rowHeight: CGFloat = 28
    private static let detailRowHeight: CGFloat = 46

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title {
                HStack {
                    Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.secondary)
                    Spacer()
                    if let hint { Text(hint).font(Theme.shortcut).foregroundStyle(Theme.faint) }
                }
                .padding(.horizontal, 10)
                .frame(height: 24)
            }
            if contentHeight > listRoom {
                ScrollView { list }.scrollIndicators(.automatic).frame(height: listRoom)
            } else {
                list
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(.downArrow) { move(1); return .handled }
        .onKeyPress(.upArrow) { move(-1); return .handled }
        .onKeyPress(.return) {
            if let c = selectable.first(where: { $0.id == highlighted }) { choose(c) }
            return .handled
        }
        .onAppear {
            highlighted = (selectable.first { $0.checked } ?? selectable.first)?.id
            focused = true
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(choices) { c in
                if c.isDivider {
                    Rectangle().fill(Theme.separator).frame(height: 0.5).padding(.vertical, 4).padding(.horizontal, 6)
                } else if c.enabled {
                    row(c)
                } else {
                    // A line that only says something (a state, an error).
                    Text(c.title).font(Theme.small).foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                }
            }
        }
    }

    private func row(_ c: MenuChoice) -> some View {
        let lit = c.id == highlighted
        return Button { choose(c) } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.accent)
                        .opacity(c.checked ? 1 : 0)
                        .frame(width: 16)
                    if let dot = c.dot { Circle().fill(dot).frame(width: 7, height: 7) }
                    Text(c.title).font(c.checked ? Theme.controlMedium : Theme.control).foregroundStyle(Theme.text)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                if let detail = c.detail {
                    // Under the title: past the check (and the dot).
                    Text(detail).font(.system(size: 11)).foregroundStyle(Theme.secondary).lineLimit(1).truncationMode(.tail)
                        .padding(.leading, 24 + (c.dot == nil ? 0 : 15))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, c.detail == nil ? 6 : 7)
            .frame(minHeight: Self.rowHeight)
            .background(c.checked ? Theme.selection : lit ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { if $0 { highlighted = c.id } }
    }

    private var selectable: [MenuChoice] { choices.filter { $0.enabled && !$0.isDivider } }

    /// The list's height, to know whether it needs to scroll.
    private var contentHeight: CGFloat {
        choices.reduce(0) { sum, c in
            sum + (c.isDivider ? 9 : !c.enabled ? 30 : c.detail == nil ? Self.rowHeight : Self.detailRowHeight)
        }
    }

    /// The room for the list: what's above the control, less the title and the panel's padding.
    private var listRoom: CGFloat { maxHeight - (title == nil ? 0 : 24) - 12 }

    private func move(_ step: Int) {
        let rows = selectable
        guard !rows.isEmpty else { return }
        let i = rows.firstIndex { $0.id == highlighted } ?? (step > 0 ? -1 : rows.count)
        highlighted = rows[min(max(i + step, 0), rows.count - 1)].id
    }

    private func choose(_ c: MenuChoice) {
        // Closed first: the keyboard goes back to the composer, then the choice applies.
        FloatingPanel.shared.close()
        c.action()
    }
}
