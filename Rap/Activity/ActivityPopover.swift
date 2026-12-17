import SwiftUI

/// The notifications dropdown, under the eye in the title bar (after Rex's):
/// grouped by kind (Attention, Error, Done, then Working), each row the conversation,
/// its project, how long ago and its key. A click, ⌘1…⌘9 or ⏎ goes there,
/// which clears it; ↑↓ move.
struct ActivityPopover: View {
    @ObservedObject var center: ActivityCenter
    let open: (ActivityCenter.Entry) -> Void
    /// Drawn to an image (debug): no scroll view, which ImageRenderer can't draw.
    var forImage = false

    @State private var highlighted: UUID?
    @FocusState private var focused: Bool

    private var groups: [(section: ActivityCenter.Section, entries: [ActivityCenter.Entry])] { center.groups }
    private var flat: [ActivityCenter.Entry] { groups.flatMap(\.entries) }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            if flat.isEmpty {
                Text("No notifications")
                    .font(Theme.control).foregroundStyle(Theme.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .frame(height: 44)
            } else if forImage {
                rows
            } else {
                ScrollView { rows }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(maxHeight: 460)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        // The keyboard: ↑↓ and ⏎ (⌘1…⌘9 come through AppDelegate, as the project dropdown's do).
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(.downArrow) { move(1); return .handled }
        .onKeyPress(.upArrow) { move(-1); return .handled }
        .onKeyPress(.return) {
            if let e = flat.first(where: { $0.id == highlighted }) ?? flat.first { open(e) }
            return .handled
        }
        .onAppear {
            highlighted = flat.first?.id
            focused = true
        }
        .onChange(of: flat.map(\.id)) {
            if !flat.contains(where: { $0.id == highlighted }) { highlighted = flat.first?.id }
            FloatingPanel.shared.fitToContent()
        }
    }

    private var rows: some View {
        let numbers = Dictionary(uniqueKeysWithValues: flat.enumerated().map { ($1.id, $0 + 1) })
        return VStack(alignment: .leading, spacing: 1) {
            ForEach(groups, id: \.section) { group in
                Text(group.section.title).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.secondary)
                    .padding(.horizontal, 10).padding(.top, 6).frame(height: 24, alignment: .bottom)
                ForEach(group.entries) { row($0, number: numbers[$0.id].flatMap { $0 <= 9 ? $0 : nil }) }
            }
        }
    }

    private func row(_ e: ActivityCenter.Entry, number: Int?) -> some View {
        let lit = e.id == highlighted
        let dim: Color = lit ? .white.opacity(0.75) : Theme.secondary
        return Button { open(e) } label: {
            HStack(spacing: 10) {
                SectionBadge(section: e.section)
                VStack(alignment: .leading, spacing: 1) {
                    Text(e.title).font(Theme.controlMedium).foregroundStyle(lit ? .white : Theme.text)
                    Text([e.project?.name, e.detail].compactMap { $0 }.joined(separator: " · "))
                        .font(Theme.small).foregroundStyle(dim)
                }
                .lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 1) {
                    Text(number.map { "⌘\($0)" } ?? "").font(Theme.shortcut).foregroundStyle(dim)
                    TimelineView(.periodic(from: .now, by: 30)) { _ in
                        Text(Self.ago(e.date)).font(Theme.small.monospacedDigit()).foregroundStyle(dim)
                    }
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 44)
            .background(lit ? Theme.accent : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { if $0 { highlighted = e.id } }
        .help("Go to \(e.title)" + (number.map { " (⌘\($0))" } ?? ""))
    }

    private func move(_ step: Int) {
        let list = flat
        guard !list.isEmpty else { return }
        let i = list.firstIndex { $0.id == highlighted } ?? (step > 0 ? -1 : list.count)
        highlighted = list[min(max(i + step, 0), list.count - 1)].id
    }

    /// "now", "4m", "2h", "3d".
    static func ago(_ date: Date, now: Date = Date()) -> String {
        let s = Int(now.timeIntervalSince(date))
        if s < 60 { return "now" }
        if s < 3600 { return "\(s / 60)m" }
        if s < 86400 { return "\(s / 3600)h" }
        return "\(s / 86400)d"
    }
}

/// A row's mark: its kind's badge, or a spinner for one still working.
struct SectionBadge: View {
    let section: ActivityCenter.Section

    var body: some View {
        switch section {
        case .alert(let kind): KindBadge(kind: kind)
        case .working:
            WorkingSpinner(size: 12)
                .frame(width: 22, height: 22)
                .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 22 * 0.27, style: .continuous))
        }
    }
}

/// A kind's mark: a small rounded square in its colour with a white symbol.
struct KindBadge: View {
    let kind: Conversation.Alert
    var size: CGFloat = 22

    var body: some View {
        Image(systemName: kind.symbol).font(.system(size: size * 0.5, weight: .bold)).foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(kind.color, in: RoundedRectangle(cornerRadius: size * 0.27, style: .continuous))
    }
}

extension Conversation.Alert {
    var symbol: String {
        switch self {
        case .done: "checkmark"
        case .error: "exclamationmark.triangle.fill"
        case .attention: "hand.raised.fill"
        }
    }

    var color: Color {
        switch self {
        case .done: Color(hex: 0x30D158)
        case .error: Theme.error
        case .attention: Theme.attention
        }
    }
}
