import SwiftUI

/// The transcript as the Mac's Monospace design draws it (Rap/ConversationView/
/// TranscriptView.swift), in one column: the prompt as a row with a blue ❯, tool steps
/// collapsed to one grey line, the reply indented under them, the time under the turn.
/// Read-only: the rows and their words are the shared ones (Rap/Transcript).
struct PhoneTranscriptView: View {
    @ObservedObject var transcript: Transcript
    let cwd: String
    /// How many rows are drawn, counted from the end. A Mac keeps up to 20,000 entries of a
    /// conversation for a device, which is thousands of rows: all of them at once took the
    /// phone many seconds to lay out. The end is what's wanted; the rest is a tap away.
    @State private var shown = PhoneTranscriptView.page

    static let page = 120

    var body: some View {
        let all = TranscriptRow.rows(transcript.items)
        // Not lazy, as on the Mac: a lazy stack estimates the heights of rows it hasn't built,
        // and following the end of a transcript that is still growing then jumps.
        VStack(alignment: .leading, spacing: 18) {
            if all.count > shown {
                Button { shown += Self.page * 2 } label: {
                    Text("Show earlier · \(all.count - shown) more").font(PhoneTheme.contentSmall)
                        .foregroundStyle(PhoneTheme.accent)
                        .frame(maxWidth: .infinity).padding(.vertical, 8)
                        .background(PhoneTheme.field, in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
            }
            ForEach(all.suffix(shown)) { row in
                switch row {
                case .item(let item): ItemView(item: item, cwd: cwd).opacity(item.carried ? 0.45 : 1)
                case .steps(let items): StepsView(items: items, cwd: cwd)
                }
            }
        }
        .font(PhoneTheme.content)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ItemView: View {
    @ObservedObject var item: ConversationItem
    let cwd: String

    var body: some View {
        switch item.kind {
        case .user: PromptRow(item: item)
        case .assistant: ReplyView(item: item)
        case .thinking: ThinkingView(item: item)
        case .notice: Text(item.text).foregroundStyle(PhoneTheme.faint).padding(.leading, PhoneTheme.indent)
        case .warning: Text(item.text).foregroundStyle(PhoneTheme.attention).padding(.leading, PhoneTheme.indent)
        case .error:
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                StepDot(color: PhoneTheme.error)
                Text(item.text).foregroundStyle(PhoneTheme.error).lineSpacing(PhoneTheme.contentLineSpacing)
            }
        case .tool: StepsView(items: [item], cwd: cwd)
        }
    }
}

private struct PromptRow: View {
    @ObservedObject var item: ConversationItem

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("❯").foregroundStyle(item.queued ? PhoneTheme.faint : PhoneTheme.accent)
            // As typed: no Markdown.
            Text(item.text).foregroundStyle(item.queued ? PhoneTheme.secondary : .white)
                .lineSpacing(PhoneTheme.contentLineSpacing)
                .textSelection(.enabled)
            Spacer(minLength: 0)
            if item.queued { Text("queued").font(PhoneTheme.contentSmall).foregroundStyle(PhoneTheme.faint) }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(item.queued ? .clear : PhoneTheme.promptFill, in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            if item.queued {
                RoundedRectangle(cornerRadius: 8).strokeBorder(PhoneTheme.faint, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
        }
    }
}

private struct ReplyView: View {
    @ObservedObject var item: ConversationItem

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PhoneMarkdownView(text: item.text)
            if item.endsTurn {
                // Drawn again each minute, so "2 minutes ago" stays true.
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    if let line = TranscriptWording.turnTime(item, now: context.date) {
                        Text(line).font(PhoneTheme.contentSmall).foregroundStyle(PhoneTheme.faint)
                    }
                }
            }
        }
        .padding(.leading, PhoneTheme.indent)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contextMenu {
            Button("Copy Response", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = item.turnText.isEmpty ? item.text : item.turnText
            }
        }
    }
}

private struct ThinkingView: View {
    @ObservedObject var item: ConversationItem
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { open.toggle() } label: {
                HStack(spacing: 8) {
                    Text("✻").foregroundStyle(PhoneTheme.faint)
                    Text(item.finalized ? "Thought" : "Thinking…").foregroundStyle(PhoneTheme.secondary)
                    Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 10)).foregroundStyle(PhoneTheme.faint)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                Text(item.text).font(PhoneTheme.contentSmall).foregroundStyle(PhoneTheme.faint).lineSpacing(4)
                    .padding(.leading, PhoneTheme.indent)
            }
        }
    }
}

/// A run of tool calls as one grey line; tap for each step and its result.
private struct StepsView: View {
    let items: [ConversationItem]
    let cwd: String
    @State private var open = false

    var body: some View {
        // The line is drawn by a view that watches each tool, so it turns from running to done.
        VStack(alignment: .leading, spacing: 8) {
            Button { open.toggle() } label: { StepsLine(tools: items.filter { $0.kind == .tool }, cwd: cwd, open: open) }
                .buttonStyle(.plain)
            if open {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(items) { StepView(item: $0, cwd: cwd) }
                }
                .padding(.leading, PhoneTheme.indent)
            }
        }
        .opacity(items.first?.carried == true ? 0.45 : 1)
    }
}

private struct StepsLine: View {
    let tools: [ConversationItem]
    let cwd: String
    let open: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            RunningDot(tools: tools)
            // The Mac's line is wider: here it gets two lines, and is cut in the middle when
            // that isn't enough, so what follows the summary ("· 2 steps", "· failed") stays.
            (Text(TranscriptWording.stepSummary(tools, cwd: cwd)).foregroundColor(PhoneTheme.secondary)
             + Text(TranscriptWording.stepDetail(tools, waiting: false)).foregroundColor(PhoneTheme.faint))
                .lineLimit(open ? nil : 2)
                .truncationMode(.middle)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}

/// Blue while any of the steps is still running.
private struct RunningDot: View {
    let tools: [ConversationItem]

    var body: some View {
        if let first = tools.first {
            Dot(item: first, rest: Array(tools.dropFirst()), running: false)
        } else {
            StepDot(color: PhoneTheme.secondary)
        }
    }

    /// Watches one tool and passes on to the next, since a view observes a fixed number of objects.
    private struct Dot: View {
        @ObservedObject var item: ConversationItem
        let rest: [ConversationItem]
        let running: Bool

        var body: some View {
            let now = running || !item.finalized
            if let next = rest.first {
                Dot(item: next, rest: Array(rest.dropFirst()), running: now)
            } else {
                StepDot(color: now ? PhoneTheme.accent : PhoneTheme.secondary)
            }
        }
    }
}

private struct StepView: View {
    @ObservedObject var item: ConversationItem
    let cwd: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if item.kind == .thinking {
                Text("✻ " + item.text).font(PhoneTheme.contentSmall).foregroundStyle(PhoneTheme.faint).lineLimit(6)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(ToolInfo.line(item.toolName, item.input, cwd: cwd)).foregroundStyle(PhoneTheme.text)
                    if let s = item.elapsed, !item.finalized { Text("\(Int(s))s").foregroundStyle(PhoneTheme.faint) }
                }
                if let result = item.result, !result.isEmpty {
                    Text(ToolInfo.resultPreview(result)).font(PhoneTheme.contentSmall)
                        .foregroundStyle(item.resultIsError ? PhoneTheme.error : PhoneTheme.faint).lineSpacing(3)
                }
                ForEach(item.children) { child in
                    Text("↳ " + ToolInfo.line(child.toolName, child.input, cwd: cwd)).font(PhoneTheme.contentSmall)
                        .foregroundStyle(PhoneTheme.faint)
                }
            }
        }
    }
}

/// The Mac's ⏺ before a step or an error. Drawn, because the phone shows that character as
/// an emoji.
private struct StepDot: View {
    let color: Color
    @ScaledMetric(relativeTo: .subheadline) private var size: CGFloat = 9

    var body: some View {
        Circle().fill(color).frame(width: size, height: size)
            // On the first line's middle, where the character sat.
            .alignmentGuide(.firstTextBaseline) { $0[.bottom] + size * 0.25 }
            .frame(width: size + 3, alignment: .leading)
            .accessibilityHidden(true)
    }
}

/// Said in place of a transcript with nothing in it.
struct EmptyTranscriptNote: View {
    @ObservedObject var transcript: Transcript

    var body: some View {
        if transcript.items.isEmpty {
            Text("Nothing here yet").font(PhoneTheme.content).foregroundStyle(PhoneTheme.faint)
        }
    }
}
