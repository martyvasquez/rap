import SwiftUI

/// The notifications dropdown, under the eye in the title bar (after Rex's):
/// grouped by kind (Attention, Error, Done), each row the conversation,
/// its project and how long ago. Click or ⏎ goes there, which clears it.
/// A filter at the bottom; ↑↓ move.
struct ActivityPopover: View {
    @ObservedObject var center: ActivityCenter
    let open: (ActivityCenter.Entry) -> Void
    /// Drawn to an image (debug): no scroll view or text field, which ImageRenderer can't draw.
    var forImage = false

    @State private var filter = ""
    @State private var highlighted: UUID?
    @FocusState private var filterFocused: Bool

    private var groups: [(kind: ActivityCenter.Kind, entries: [ActivityCenter.Entry])] { center.groups(filter: filter) }
    private var flat: [ActivityCenter.Entry] { groups.flatMap(\.entries) }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            if flat.isEmpty {
                Text(center.count == 0 ? "No notifications" : "No matches")
                    .font(Theme.control).foregroundStyle(Theme.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .frame(height: 44)
            } else if forImage {
                rows
            } else {
                ScrollView { rows }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(maxHeight: 420)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !forImage { filterField.padding(.top, 4) }
        }
        .onAppear {
            highlighted = flat.first?.id
            filterFocused = true
        }
        .onChange(of: filter) {
            highlighted = flat.first?.id
            FloatingPanel.shared.fitToContent()
        }
        .onChange(of: center.entries.map(\.id)) {
            if !flat.contains(where: { $0.id == highlighted }) { highlighted = flat.first?.id }
            FloatingPanel.shared.fitToContent()
        }
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(groups, id: \.kind) { group in
                Text(group.kind.title).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.secondary)
                    .padding(.horizontal, 10).padding(.top, 6).frame(height: 24, alignment: .bottom)
                ForEach(group.entries) { row($0) }
            }
        }
    }

    private func row(_ e: ActivityCenter.Entry) -> some View {
        let lit = e.id == highlighted
        return Button { open(e) } label: {
            HStack(spacing: 10) {
                KindBadge(kind: e.kind)
                VStack(alignment: .leading, spacing: 1) {
                    Text(e.title).font(Theme.controlMedium).foregroundStyle(lit ? .white : Theme.text)
                    Text(e.project?.name ?? "").font(Theme.small).foregroundStyle(lit ? .white.opacity(0.75) : Theme.secondary)
                }
                .lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 8)
                TimelineView(.periodic(from: .now, by: 30)) { _ in
                    Text(Self.ago(e.date)).font(Theme.small.monospacedDigit())
                        .foregroundStyle(lit ? .white.opacity(0.75) : Theme.secondary)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 44)
            .background(lit ? Theme.accent : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { if $0 { highlighted = e.id } }
        .help("Go to \(e.title)")
    }

    private var filterField: some View {
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal.decrease.circle").font(.system(size: 13)).foregroundStyle(Theme.secondary)
            TextField("", text: $filter, prompt: Text("Filter").foregroundStyle(Theme.faint))
                .textFieldStyle(.plain)
                .font(Theme.control)
                .foregroundStyle(Theme.text)
                .focused($filterFocused)
                .onKeyPress(.downArrow) { move(1); return .handled }
                .onKeyPress(.upArrow) { move(-1); return .handled }
                .onSubmit { if let e = flat.first(where: { $0.id == highlighted }) ?? flat.first { open(e) } }
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(Theme.filterField, in: RoundedRectangle(cornerRadius: 8))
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
