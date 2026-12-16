import SwiftUI

/// The transcript as the Monospace design draws it: the prompt as a row
/// with a blue ❯, tool steps collapsed to one grey line, the reply indented
/// under them, the time under the turn.
struct TranscriptView: View {
    @ObservedObject var conversation: Conversation

    /// Rows: consecutive tool calls (and the thinking between them) are one step line.
    enum Row: Identifiable {
        case item(ConversationItem)
        case steps([ConversationItem])

        var id: String {
            switch self {
            case .item(let i): i.id
            case .steps(let items): "steps-" + (items.first?.id ?? "")
            }
        }
    }

    static func rows(_ items: [ConversationItem]) -> [Row] {
        var rows: [Row] = []
        var steps: [ConversationItem] = []
        func flush() { if !steps.isEmpty { rows.append(.steps(steps)); steps = [] } }
        for item in items {
            switch item.kind {
            case .tool: steps.append(item)
            case .thinking: if steps.isEmpty { rows.append(.item(item)) } else { steps.append(item) }
            default: flush(); rows.append(.item(item))
            }
        }
        flush()
        return rows
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 18) {
            ForEach(Self.rows(conversation.items)) { row in
                switch row {
                case .item(let item): ItemView(item: item, conversation: conversation)
                case .steps(let items): StepsView(items: items, conversation: conversation)
                }
            }
        }
        .font(Theme.content)
    }
}

private struct ItemView: View {
    @ObservedObject var item: ConversationItem
    let conversation: Conversation

    var body: some View {
        switch item.kind {
        case .user: PromptRow(item: item)
        case .assistant: ReplyView(item: item)
        case .thinking: ThinkingView(item: item)
        case .notice: Text(item.text).foregroundStyle(Theme.faint).padding(.leading, 22)
        case .warning: Text(item.text).foregroundStyle(Theme.attention).padding(.leading, 22)
        case .error:
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("⏺").foregroundStyle(Theme.error)
                Text(item.text).foregroundStyle(Theme.error).lineSpacing(Theme.contentLineSpacing)
            }
        case .tool: StepsView(items: [item], conversation: conversation)
        }
    }
}

private struct PromptRow: View {
    @ObservedObject var item: ConversationItem

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("❯").foregroundStyle(item.queued ? Theme.faint : Theme.accent)
                Text(item.text).foregroundStyle(item.queued ? Theme.secondary : .white).lineSpacing(Theme.contentLineSpacing)
                Spacer(minLength: 0)
                if item.queued { Text("queued").font(Theme.contentSmall).foregroundStyle(Theme.faint) }
            }
            if !item.images.isEmpty {
                HStack(spacing: 8) {
                    ForEach(Array(item.images.enumerated()), id: \.offset) { _, image in
                        Image(nsImage: image).resizable().scaledToFill().frame(width: 64, height: 64)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                }
                .padding(.leading, 20)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(item.queued ? .clear : Theme.promptFill, in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            if item.queued {
                RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.faint, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
        }
    }
}

private struct ReplyView: View {
    @ObservedObject var item: ConversationItem

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            MarkdownView(text: item.text)
            if item.endsTurn, let line = timeLine {
                Text(line).font(Theme.contentSmall).foregroundStyle(Theme.faint)
            }
        }
        .padding(.leading, 22)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var timeLine: String? {
        var parts: [String] = []
        if let d = item.finishedAt ?? item.date {
            parts.append(Date().timeIntervalSince(d) < 60 ? "just now" : Self.relative.localizedString(for: d, relativeTo: Date()))
        }
        if let s = item.turnDuration { parts.append(s < 60 ? "\(s)s" : "\(s / 60)m \(s % 60)s") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return f
    }()
}

private struct ThinkingView: View {
    @ObservedObject var item: ConversationItem
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { open.toggle() } label: {
                HStack(spacing: 10) {
                    Text("✻").foregroundStyle(Theme.faint)
                    Text(item.finalized ? "Thought" : "Thinking…").foregroundStyle(Theme.secondary)
                    Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 9)).foregroundStyle(Theme.faint)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                Text(item.text).font(Theme.contentSmall).foregroundStyle(Theme.faint).lineSpacing(4).padding(.leading, 22)
            }
        }
    }
}

/// A run of tool calls as one grey line; click for each step and its result.
private struct StepsView: View {
    let items: [ConversationItem]
    @ObservedObject var conversation: Conversation
    @State private var open = false

    private var tools: [ConversationItem] { items.filter { $0.kind == .tool } }
    private var waiting: Bool {
        let ids = Set(conversation.requests.compactMap(\.permission.toolUseID))
        return tools.contains { ids.contains($0.id) }
    }
    private var running: Bool { tools.contains { !$0.finalized } }
    private var failed: Bool { tools.contains { $0.resultIsError } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { open.toggle() } label: {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("⏺").foregroundStyle(waiting ? Theme.attention : running ? Theme.accent : Theme.secondary)
                    (Text(summary).foregroundColor(waiting ? .white : Theme.secondary)
                     + Text(detail).foregroundColor(waiting ? Theme.secondary : Theme.faint))
                        .lineLimit(open ? nil : 1)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(items) { StepView(item: $0, cwd: conversation.cwd) }
                }
                .padding(.leading, 22)
            }
        }
    }

    private var summary: String {
        let lines = tools.map { ToolInfo.line($0.toolName, $0.input, cwd: conversation.cwd) }
        guard let first = lines.first else { return "Thinking" }
        if lines.count == 1 { return first }
        return first + ", " + (lines.count == 2 ? lines[1] : "+\(lines.count - 1) more")
    }

    private var detail: String {
        if waiting { return " · waiting for you" }
        var parts: [String] = []
        if tools.count > 1 { parts.append("\(tools.count) steps") }
        if failed { parts.append(tools.count > 1 ? "some failed" : "failed") }
        return parts.isEmpty ? "" : " · " + parts.joined(separator: " · ")
    }
}

private struct StepView: View {
    @ObservedObject var item: ConversationItem
    let cwd: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if item.kind == .thinking {
                Text("✻ " + item.text).font(Theme.contentSmall).foregroundStyle(Theme.faint).lineLimit(6)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(ToolInfo.line(item.toolName, item.input, cwd: cwd)).foregroundStyle(Theme.text)
                    if let s = item.elapsed, !item.finalized { Text("\(Int(s))s").foregroundStyle(Theme.faint) }
                }
                if let result = item.result, !result.isEmpty {
                    Text(ToolInfo.resultPreview(result)).font(Theme.contentSmall)
                        .foregroundStyle(item.resultIsError ? Theme.error : Theme.faint).lineSpacing(3)
                }
                ForEach(item.children) { child in
                    Text("↳ " + ToolInfo.line(child.toolName, child.input, cwd: cwd)).font(Theme.contentSmall).foregroundStyle(Theme.faint)
                }
            }
        }
    }
}
