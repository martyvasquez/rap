import RapSessionContract
import SwiftUI

/// What the agent is waiting on, in the composer's place, as on the Mac: an orange-edged card
/// saying what's asked, and the Mac's own choices to tap. One that needs more than a pick
/// from a list says it has to be answered on the Mac.
struct PhoneRequestCard: View {
    let conversation: PhoneConversation
    let request: WirePermission
    /// How many more are waiting behind this one.
    let more: Int
    let trouble: String?
    @State private var answering: String?

    private var content: RequestContent {
        RequestContent(request, cwd: conversation.cwd, agent: conversation.summary?.agentName ?? "The agent")
    }

    var body: some View {
        let content = content
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Circle().fill(PhoneTheme.attention).frame(width: 6, height: 6)
                Text(content.title).font(.subheadline.weight(.semibold)).foregroundStyle(PhoneTheme.text)
                Spacer(minLength: 0)
                if let tool = content.tool { Text(tool).font(PhoneTheme.contentSmall).foregroundStyle(PhoneTheme.secondary).lineLimit(1) }
            }
            if content.body != .none || content.detail != nil || content.reason != nil {
                // What's asked can be long (a plan, a file): it scrolls in its well.
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        asked(content.body)
                        if let d = content.detail { Text(d).font(PhoneTheme.contentSmall).foregroundStyle(PhoneTheme.secondary) }
                        if let r = content.reason { Text(r).font(PhoneTheme.contentSmall).foregroundStyle(PhoneTheme.faint) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                }
                .frame(maxHeight: 220)
                .fixedSize(horizontal: false, vertical: true)
                .background(PhoneTheme.chrome, in: RoundedRectangle(cornerRadius: 9))
            }
            if content.answerable {
                let usual = RequestContent.usual(request.choices)
                VStack(spacing: 6) {
                    ForEach(Array(request.choices.enumerated()), id: \.element.id) { i, choice in
                        Button { answer(choice) } label: { ChoiceRow(number: i + 1, label: choice.label, first: i == usual, busy: answering == choice.id) }
                            .buttonStyle(.plain)
                    }
                }
                .disabled(answering != nil || trouble != nil)
            } else {
                Text("This one has to be answered on your Mac.").font(PhoneTheme.contentSmall).foregroundStyle(PhoneTheme.secondary)
            }
            if let refusal = conversation.refusal {
                Text(refusal).font(PhoneTheme.contentSmall).foregroundStyle(PhoneTheme.error)
            } else if let trouble {
                Text(trouble).font(PhoneTheme.contentSmall).foregroundStyle(PhoneTheme.faint)
            } else if more > 0 {
                Text(more == 1 ? "1 more is waiting after this" : "\(more) more are waiting after this")
                    .font(PhoneTheme.contentSmall).foregroundStyle(PhoneTheme.faint)
            }
        }
        .font(PhoneTheme.content)
        .padding(14)
        .background(PhoneTheme.field, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(PhoneTheme.attention.opacity(0.45), lineWidth: 1))
        .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 8)
        .background(PhoneTheme.page)
    }

    @ViewBuilder private func asked(_ body: RequestContent.Body) -> some View {
        switch body {
        case .command(let command):
            (Text("$ ").foregroundColor(PhoneTheme.secondary) + Text(command).foregroundColor(.white))
                .lineSpacing(4).textSelection(.enabled)
        case .file(let path, let diff, let preview):
            Text(path).foregroundStyle(.white)
            if !diff.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(diff.enumerated()), id: \.offset) { _, line in
                        Text(line.text).foregroundStyle(line.added ? PhoneTheme.added : PhoneTheme.error).lineLimit(1)
                    }
                }
                .font(PhoneTheme.contentSmall)
            }
            if let preview { Text(preview).font(PhoneTheme.contentSmall).foregroundStyle(PhoneTheme.secondary).lineSpacing(3) }
        case .plan(let plan):
            PhoneMarkdownView(text: plan)
        case .question(let question):
            Text(question).foregroundStyle(.white).lineSpacing(PhoneTheme.contentLineSpacing)
        case .text(let words):
            Text(words).foregroundStyle(.white).lineLimit(12).textSelection(.enabled)
        case .none:
            EmptyView()
        }
    }

    private func answer(_ choice: WireChoice) {
        guard answering == nil else { return }
        answering = choice.id
        // The card goes when the Mac says the request is no longer waiting.
        Task {
            _ = await conversation.respond(to: request.id, choice: choice.id)
            answering = nil
        }
    }
}

private struct ChoiceRow: View {
    let number: Int
    let label: String
    let first: Bool
    let busy: Bool
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(number)").foregroundStyle(first ? PhoneTheme.accent : PhoneTheme.faint)
            Text(label).foregroundStyle(enabled || busy ? PhoneTheme.text : PhoneTheme.faint)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            if busy { ProgressView().controlSize(.small) }
        }
        .padding(.horizontal, 12).padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(first ? PhoneTheme.accent.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(first ? PhoneTheme.accent.opacity(0.55) : Color.white.opacity(0.08)))
        .contentShape(Rectangle())
    }
}
