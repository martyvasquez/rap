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
        // Not lazy: a LazyVStack estimates the heights of rows it hasn't
        // built, and on sending a prompt its estimate jumped (by about the
        // previous long reply's height) while the view followed the end, so
        // the transcript showed blank until the reply came (2026-12-17).
        // Laying out every row costs little: the history read is capped
        // (this session's last 1,500 entries, 228 items, drew in 350 ms).
        VStack(alignment: .leading, spacing: 18) {
            ForEach(Self.rows(conversation.items)) { row in
                switch row {
                case .item(let item): ItemView(item: item, conversation: conversation).opacity(item.carried ? 0.45 : 1)
                case .steps(let items): StepsView(items: items, conversation: conversation).opacity(items.first?.carried == true ? 0.45 : 1)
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
        case .user: PromptRow(item: item, conversation: conversation)
        case .assistant: ReplyView(item: item, conversation: conversation)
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
    let conversation: Conversation
    @State private var hovering = false

    var body: some View {
        let parts = QuoteFormat.split(item.text)
        VStack(alignment: .leading, spacing: 8) {
            // Top-aligned: a text view has no baseline for SwiftUI to match.
            HStack(alignment: .top, spacing: 10) {
                Text("❯").foregroundStyle(item.queued ? Theme.faint : Theme.accent)
                VStack(alignment: .leading, spacing: 8) {
                    if !parts.quotes.isEmpty {
                        SentQuotes(quotes: parts.quotes, messageID: item.id, conversation: conversation)
                    }
                    if !parts.text.isEmpty {
                        // A text view, so a selection can run on into the replies.
                        SelectableText(text: Self.prompt(parts.text, queued: item.queued))
                    }
                }
                Spacer(minLength: 0)
                if item.queued { Text("queued").font(Theme.contentSmall).foregroundStyle(Theme.faint) }
            }
            // Room for Copy, always, so the row keeps its size on hover.
            .padding(.trailing, item.queued ? 0 : 26)
            if !item.images.isEmpty {
                HStack(spacing: 8) {
                    ForEach(Array(item.images.enumerated()), id: \.offset) { _, image in
                        Image(nsImage: image).resizable().scaledToFill().frame(width: 64, height: 64)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .imagePreview(image)
                    }
                }
                .padding(.leading, 20)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        // Over the row, not in it: showing it on hover moves nothing.
        .overlay(alignment: .topTrailing) {
            if hovering && !item.queued {
                CopyButton(text: item.text, help: "Copy Message").padding(.top, 5).padding(.trailing, 8)
            }
        }
        .background(item.queued ? .clear : Theme.promptFill, in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            if item.queued {
                RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.faint, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
        }
        .onHover { hovering = $0 }
    }

    /// The prompt as typed (no Markdown): 13/22 SF Mono, white (grey while queued).
    static func prompt(_ text: String, queued: Bool) -> NSAttributedString {
        let para = NSMutableParagraphStyle()
        para.lineSpacing = Theme.contentLineSpacing
        return NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular),
            .foregroundColor: queued ? NSColor.white.withAlphaComponent(0.55) : NSColor.white,
            .paragraphStyle: para,
        ])
    }
}

/// Copies text; a check for a moment after.
struct CopyButton: View {
    let text: String
    var help = "Copy"
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.system(size: 11))
                .foregroundStyle(copied ? Theme.accent : Theme.secondary)
                .frame(width: 22, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(HoverFill())
        .help(copied ? "Copied" : help)
    }
}

private struct ReplyView: View {
    @ObservedObject var item: ConversationItem
    @ObservedObject var conversation: Conversation
    @Environment(\.forkAction) private var fork
    @Environment(\.handoffAction) private var handoff
    @ObservedObject private var status = AgentStatus.shared
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            MarkdownView(text: item.text)
                .environment(\.quoteAction) { [weak conversation, weak item] texts in
                    conversation?.addQuotes(texts, source: item?.id)
                }
            if item.endsTurn {
                HStack(spacing: 6) {
                    if let line = timeLine { Text(line).font(Theme.contentSmall).foregroundStyle(Theme.faint) }
                    if hovering && !item.carried {
                        CopyButton(text: item.turnText.isEmpty ? item.text : item.turnText, help: "Copy Response")
                        if !forkChoices.isEmpty {
                            ChoiceMenuButton(title: "Fork from here", width: 320) { forkChoices } label: {
                                Image(systemName: "arrow.triangle.branch").font(.system(size: 11)).foregroundStyle(Theme.secondary)
                                    .frame(width: 22, height: 22).contentShape(Rectangle())
                            }
                            .help("Fork from Here: a new tab with the conversation up to this reply")
                        }
                    }
                }
                .frame(height: 22)
            }
        }
        .padding(.leading, 22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            // A quote's source, just brought into view.
            if conversation.revealItemID == item.id {
                RoundedRectangle(cornerRadius: 8).fill(Theme.accent.opacity(0.10)).padding(.horizontal, -8).padding(.vertical, -6)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    /// A reply Claude Code has saved, in a session that exists.
    private var canFork: Bool { item.entryUUID != nil && conversation.sessionID != nil }

    /// The same agent (an exact fork), then each other agent that's on (the
    /// conversation up to here carried over as text).
    private var forkChoices: [MenuChoice] {
        var list: [MenuChoice] = []
        if let fork, canFork {
            list.append(MenuChoice(id: "fork", title: "With \(conversation.provider.agentName)",
                                   detail: "An exact copy up to this reply") { fork(item) })
        }
        if let handoff {
            let others = status.offered.filter { $0.id != conversation.provider.id }
            if !others.isEmpty, !list.isEmpty { list.append(.divider("d")) }
            for p in others {
                list.append(MenuChoice(id: "to-\(p.id)", title: "With \(p.agentName)",
                                       detail: "Carried over as text, up to this reply") { handoff(p, nil, item) })
            }
        }
        return list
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

    /// The file the step worked on, if it names one that exists.
    private var file: URL? {
        guard let p = (item.input["file_path"] ?? item.input["notebook_path"]) as? String,
              let path = FileLinks.resolve(p, root: cwd), FileManager.default.fileExists(atPath: path) else { return nil }
        return URL(fileURLWithPath: path)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if item.kind == .thinking {
                Text("✻ " + item.text).font(Theme.contentSmall).foregroundStyle(Theme.faint).lineLimit(6)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(ToolInfo.line(item.toolName, item.input, cwd: cwd)).foregroundStyle(Theme.text)
                    if let s = item.elapsed, !item.finalized { Text("\(Int(s))s").foregroundStyle(Theme.faint) }
                }
                .contentShape(Rectangle())
                // A step on a file: click to show it in the Finder; right-click for more.
                .onTapGesture { if let url = file { NSWorkspace.shared.activateFileViewerSelecting([url]) } }
                .contextMenu {
                    if let url = file {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                        Button(FileActions.appName(for: url).map { "Open in \($0)" } ?? "Open") { NSWorkspace.shared.open(url) }
                        Button("Copy Path") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(url.path, forType: .string)
                        }
                    }
                }
                .help(file.map { "\($0.path) (click to show in the Finder)" } ?? "")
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
