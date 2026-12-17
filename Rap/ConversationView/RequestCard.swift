import SwiftUI

/// What Claude Code is waiting on, in the composer's place (MonoPermission,
/// MonoQuestion): an orange-edged card with numbered choices. ↑↓ choose,
/// ⏎ confirm, 1–9 pick, esc deny. Answers go back in the SDK's format.
struct RequestCard: View {
    @ObservedObject var conversation: Conversation
    let request: Conversation.Request
    let projectName: String

    var body: some View {
        Group {
            if !request.permission.choices.isEmpty {
                ChoicesCard(conversation: conversation, request: request)
            } else {
            switch request.permission.toolName {
            case "AskUserQuestion": QuestionCard(conversation: conversation, request: request)
            case "ExitPlanMode": PlanCard(conversation: conversation, request: request)
            default: PermissionCard(conversation: conversation, request: request, projectName: projectName)
            }
            }
        }
        .padding(14)
        .background(Theme.field, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.attentionBorder, lineWidth: 1))
        .shadow(color: .black.opacity(0.10), radius: 8, y: 3)
        .id(request.id)
    }
}

// MARK: - Pieces

private struct CardHeader: View {
    let title: String
    var trailing: AnyView? = nil

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(Theme.attention).frame(width: 6, height: 6)
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
            Spacer()
            trailing
        }
    }
}

struct Choice: Identifiable {
    let id = UUID()
    var title: String
    var code: String? = nil
    var detail: String? = nil
    /// A row that opens a text field ("tell Claude what to do instead").
    var asksForText = false
    var placeholder = ""
    var action: (String) -> Void
}

/// Numbered choice rows with the keyboard handling the designs share.
private struct ChoiceList: View {
    let choices: [Choice]
    @Binding var selected: Int
    var multiSelect: Set<Int>? = nil
    let onEscape: () -> Void
    @State private var text = ""
    @State private var typing = false
    @FocusState private var focus: Field?

    enum Field: Hashable { case list, text }

    var body: some View {
        VStack(spacing: 6) {
            ForEach(Array(choices.enumerated()), id: \.element.id) { i, c in
                if c.asksForText && (typing && selected == i) {
                    textRow(i, c)
                } else {
                    row(i, c)
                }
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focus, equals: .list)
        .onAppear { focus = .list }
        .onKeyPress(.upArrow) { selected = max(0, selected - 1); return .handled }
        .onKeyPress(.downArrow) { selected = min(choices.count - 1, selected + 1); return .handled }
        .onKeyPress(.return) { choose(selected); return .handled }
        .onKeyPress(.escape) { onEscape(); return .handled }
        .onKeyPress(characters: .decimalDigits) { press in
            guard let n = Int(press.characters), n >= 1, n <= choices.count else { return .ignored }
            selected = n - 1
            choose(n - 1)
            return .handled
        }
    }

    private func choose(_ i: Int) {
        guard choices.indices.contains(i) else { return }
        if choices[i].asksForText {
            selected = i
            typing = true
            focus = .text
        } else {
            choices[i].action("")
        }
    }

    private func row(_ i: Int, _ c: Choice) -> some View {
        let lit = i == selected || multiSelect?.contains(i) == true
        return Button { selected = i; choose(i) } label: {
            HStack(spacing: 12) {
                KeyCap(text: "\(i + 1)")
                VStack(alignment: .leading, spacing: 3) {
                    (Text(c.title).font(.system(size: 13, weight: lit ? .medium : .regular))
                     + Text(c.code.map { " " + $0 } ?? "").font(Theme.contentSmall))
                        .foregroundStyle(Theme.text)
                    if let d = c.detail {
                        Text(d).font(.system(size: 12)).foregroundStyle(Theme.secondary)
                    }
                }
                Spacer(minLength: 0)
                if multiSelect?.contains(i) == true {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.accent)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .frame(minHeight: 40)
            .background(lit ? Theme.choiceSelected : .clear, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(lit ? Theme.choiceSelectedBorder : Theme.choiceBorder, lineWidth: 0.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func textRow(_ i: Int, _ c: Choice) -> some View {
        HStack(spacing: 12) {
            KeyCap(text: "\(i + 1)")
            TextField("", text: $text, prompt: Text(c.placeholder).foregroundStyle(Theme.faint))
                .textFieldStyle(.plain).font(.system(size: 13)).foregroundStyle(Theme.text)
                .focused($focus, equals: .text)
                .onSubmit {
                    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !t.isEmpty { c.action(t) }
                }
                .onKeyPress(.escape) { typing = false; focus = .list; return .handled }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(minHeight: 40)
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.choiceSelectedBorder, lineWidth: 0.5))
    }
}

struct KeyCap: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundStyle(Theme.secondary)
            .padding(.horizontal, 5).frame(minWidth: 20, minHeight: 20)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.hairline, lineWidth: 0.5))
    }
}

private struct Hints: View {
    let items: [String]
    var body: some View {
        HStack(spacing: 14) {
            ForEach(items, id: \.self) { Text($0) }
        }
        .font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.secondary)
    }
}

/// The well the command or path sits in.
private struct Well<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 6) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(Theme.chrome, in: RoundedRectangle(cornerRadius: 9))
    }
}

// MARK: - A provider's own choices

/// A request that comes with the provider's answers (Codex's accept, accept
/// for the session, decline, cancel): what it would do, then the choices
/// in its order. Esc picks its first "reject" choice.
private struct ChoicesCard: View {
    @ObservedObject var conversation: Conversation
    let request: Conversation.Request
    @State private var selected = 0

    private var p: PermissionRequest { request.permission }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            CardHeader(title: p.title ?? "Allow this?")
            if p.summary != nil || p.diff != nil || p.decisionReason != nil {
                Well {
                    if let s = p.summary, !s.isEmpty {
                        Text(p.kind == .execute ? "$ \(s)" : s).font(Theme.content).foregroundStyle(.white)
                            .lineSpacing(4).lineLimit(12).textSelection(.enabled)
                    }
                    if let d = p.diff, !d.isEmpty {
                        Text(ToolInfo.resultPreview(d, lines: 14)).font(Theme.contentSmall).foregroundStyle(Theme.secondary)
                            .lineSpacing(3).textSelection(.enabled)
                    }
                    if let reason = p.decisionReason, !reason.isEmpty {
                        Text(reason).font(Theme.contentSmall).foregroundStyle(Theme.faint)
                    }
                }
            }
            ChoiceList(choices: choices, selected: $selected, onEscape: reject)
            Hints(items: ["↑↓ choose", "⏎ confirm", "esc decline"])
        }
        // ⏎ allows once, never "always" (Grok lists that first).
        .onAppear { selected = p.choices.firstIndex { $0.kind == .allowOnce } ?? 0 }
    }

    private var choices: [Choice] {
        p.choices.map { c in Choice(title: c.label) { _ in conversation.respond(to: request, .choice(c.id)) } }
    }

    private func reject() {
        guard let c = p.choices.first(where: { $0.kind == .rejectOnce }) ?? p.choices.first(where: { $0.kind == .rejectAndStop })
        else { return }
        conversation.respond(to: request, .choice(c.id))
    }
}

// MARK: - Permission

private struct PermissionCard: View {
    @ObservedObject var conversation: Conversation
    let request: Conversation.Request
    let projectName: String
    @State private var selected = 0

    private var p: PermissionRequest { request.permission }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            CardHeader(title: title, trailing: AnyView(Text(ToolInfo.displayName(p.toolName)).font(Theme.contentSmall).foregroundStyle(Theme.secondary)))
            Well {
                preview
                // (Claude Code may repeat the path or command as the description.)
                if let d = p.description ?? (p.input["description"] as? String), !d.isEmpty,
                   d != ToolInfo.argument(p.toolName, p.input, cwd: conversation.cwd),
                   d != (p.input["file_path"] as? String), d != (p.input["command"] as? String) {
                    Text(d).font(Theme.contentSmall).foregroundStyle(Theme.secondary)
                }
                if let reason = p.decisionReason, !reason.isEmpty {
                    Text(reason).font(Theme.contentSmall).foregroundStyle(Theme.faint)
                }
            }
            ChoiceList(choices: choices, selected: $selected, onEscape: deny)
            Hints(items: ["↑↓ choose", "⏎ confirm", "esc deny"])
        }
    }

    private var title: String {
        if let t = p.title, !t.isEmpty { return t }
        switch p.toolName {
        case "Bash": return "Run this command?"
        case "Write": return "Create this file?"
        case "Edit", "MultiEdit", "NotebookEdit": return "Make this edit?"
        case "WebFetch": return "Fetch this page?"
        default: return "Allow \(ToolInfo.displayName(p.toolName))?"
        }
    }

    @ViewBuilder private var preview: some View {
        switch p.toolName {
        case "Bash":
            (Text("$ ").foregroundColor(Theme.secondary) + Text(p.input["command"] as? String ?? "").foregroundColor(.white))
                .font(Theme.content).lineSpacing(4).textSelection(.enabled)
        case "Edit", "MultiEdit":
            Text(ToolInfo.argument(p.toolName, p.input, cwd: conversation.cwd)).font(Theme.content).foregroundStyle(.white)
            DiffPreview(old: p.input["old_string"] as? String ?? "", new: p.input["new_string"] as? String ?? "")
        case "Write":
            Text(ToolInfo.argument(p.toolName, p.input, cwd: conversation.cwd)).font(Theme.content).foregroundStyle(.white)
            Text(ToolInfo.resultPreview(p.input["content"] as? String ?? "", lines: 12))
                .font(Theme.contentSmall).foregroundStyle(Theme.secondary).lineSpacing(3)
        default:
            let arg = ToolInfo.argument(p.toolName, p.input, cwd: conversation.cwd)
            Text(arg.isEmpty ? Self.pretty(p.input) : arg).font(Theme.content).foregroundStyle(.white).lineLimit(12)
                .textSelection(.enabled)
        }
    }

    private var choices: [Choice] {
        var list = [Choice(title: "Allow once") { _ in conversation.respond(to: request, .allow()) }]
        if let always = alwaysChoice { list.append(always) }
        list.append(Choice(title: "Deny and tell Claude what to do instead", asksForText: true,
                           placeholder: "Tell Claude what to do instead, then ⏎") { text in
            conversation.respond(to: request, .deny(message: text, interrupt: false))
        })
        return list
    }

    /// "Always allow `git push` in rap", from Claude Code's suggestions.
    private var alwaysChoice: Choice? {
        guard !p.suggestions.isEmpty else { return nil }
        var what: [String] = []
        var destination = "this session"
        var mode: String?
        for s in p.suggestions {
            switch s["type"] as? String {
            case "addRules", "replaceRules":
                for r in s["rules"] as? [JSONObject] ?? [] {
                    let content = (r["ruleContent"] as? String).map { $0.replacingOccurrences(of: ":*", with: "") }
                    what.append(content ?? (r["toolName"] as? String ?? ""))
                }
            case "setMode": mode = s["mode"] as? String
            case "addDirectories":
                what += (s["directories"] as? [String] ?? []).map { ($0 as NSString).abbreviatingWithTildeInPath }
            default: break
            }
            switch s["destination"] as? String {
            case "localSettings", "projectSettings": destination = "in \(projectName)"
            case "userSettings": destination = "everywhere"
            default: break
            }
        }
        let allow: (String) -> Void = { _ in conversation.respond(to: request, .allow(updatedPermissions: p.suggestions)) }
        if mode == "acceptEdits" {
            return Choice(title: "Allow all edits this session", detail: "Edits won’t ask again until you change the mode.", action: allow)
        }
        let joined = what.filter { !$0.isEmpty }.joined(separator: ", ")
        let detail = destination == "this session" ? "You won’t be asked again this session."
            : destination == "everywhere" ? "You won’t be asked again in any project." : "You won’t be asked again in this project."
        return Choice(title: "Always allow", code: joined.isEmpty ? nil : String(joined.prefix(60)) + " " + destination,
                      detail: detail, action: allow)
    }

    private func deny() { conversation.respond(to: request, .deny(message: "The user rejected this.", interrupt: true)) }

    static func pretty(_ input: JSONObject) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: input, options: [.prettyPrinted, .sortedKeys]) else { return "" }
        return String(decoding: d, as: UTF8.self)
    }
}

/// An Edit's old and new text, as − and + lines.
private struct DiffPreview: View {
    let old: String
    let new: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, l in
                Text(l.text).foregroundStyle(l.added ? Color(hex: 0x7FD88F) : Theme.error).lineLimit(1)
            }
        }
        .font(Theme.contentSmall)
    }
    private var lines: [(text: String, added: Bool)] {
        let o = old.split(separator: "\n", omittingEmptySubsequences: false).prefix(10).map { ("- " + $0, false) }
        let n = new.split(separator: "\n", omittingEmptySubsequences: false).prefix(10).map { ("+ " + $0, true) }
        return o + n
    }
}

// MARK: - Questions (AskUserQuestion)

private struct QuestionCard: View {
    @ObservedObject var conversation: Conversation
    let request: Conversation.Request
    @State private var index = 0
    @State private var selected = 0
    @State private var picked: [Int: Set<Int>] = [:]
    @State private var answers: [String: String] = [:]

    private var questions: [JSONObject] { request.permission.input["questions"] as? [JSONObject] ?? [] }
    private var question: JSONObject { questions.indices.contains(index) ? questions[index] : [:] }
    private var options: [JSONObject] { question["options"] as? [JSONObject] ?? [] }
    private var multi: Bool { question["multiSelect"] as? Bool == true }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            CardHeader(title: questions.count == 1 ? "Claude has a question" : "Claude has \(questions.count) questions",
                       trailing: questions.count > 1 ? AnyView(progress) : nil)
            Text(question["question"] as? String ?? "").font(Theme.content).foregroundStyle(.white).lineSpacing(8)
            ChoiceList(choices: choices, selected: $selected, multiSelect: multi ? picked[index] ?? [] : nil, onEscape: skipAll)
                .id(index)
            HStack(spacing: 8) {
                Hints(items: ["↑↓ choose", index == questions.count - 1 ? "⏎ answer" : "⏎ next", "esc skip all"])
                Spacer()
                Button("Skip") { next(answer: nil) }.buttonStyle(CardButton())
                if multi {
                    Button(index == questions.count - 1 ? "Answer" : "Next") { next(answer: multiAnswer) }
                        .buttonStyle(CardButton(primary: true))
                }
            }
        }
    }

    private var progress: some View {
        HStack(spacing: 6) {
            ForEach(questions.indices, id: \.self) { i in
                RoundedRectangle(cornerRadius: 2).fill(i <= index ? Theme.accent : Color.white.opacity(0.15)).frame(width: 14, height: 4)
            }
            Text("\(index + 1) of \(questions.count)").font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.secondary)
        }
    }

    private var choices: [Choice] {
        var list = options.enumerated().map { i, o in
            Choice(title: o["label"] as? String ?? "", detail: o["description"] as? String) { _ in
                if multi {
                    var s = picked[index] ?? []
                    if s.contains(i) { s.remove(i) } else { s.insert(i) }
                    picked[index] = s
                } else {
                    next(answer: o["label"] as? String)
                }
            }
        }
        list.append(Choice(title: "Type your own answer", asksForText: true, placeholder: "Type your own answer…") { text in
            next(answer: multi ? ([multiAnswer, text].compactMap { $0 }.joined(separator: ", ")) : text)
        })
        return list
    }

    private var multiAnswer: String? {
        let labels = (picked[index] ?? []).sorted().compactMap { options.indices.contains($0) ? options[$0]["label"] as? String : nil }
        return labels.isEmpty ? nil : labels.joined(separator: ", ")
    }

    private func next(answer: String?) {
        if let answer, let q = question["question"] as? String { answers[q] = answer }
        if index + 1 < questions.count {
            index += 1
            selected = 0
            return
        }
        if answers.isEmpty { skipAll(); return }
        var input = request.permission.input
        input["answers"] = answers
        conversation.respond(to: request, .allow(updatedInput: input))
    }

    private func skipAll() {
        conversation.respond(to: request, .deny(message: "The user declined to answer.", interrupt: true))
    }
}

// MARK: - Plan approval (ExitPlanMode)

private struct PlanCard: View {
    @ObservedObject var conversation: Conversation
    let request: Conversation.Request
    @State private var selected = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            CardHeader(title: "Ready to code? Here is Claude’s plan")
            ScrollView {
                MarkdownView(text: request.permission.input["plan"] as? String ?? "")
                    .font(Theme.content)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12).padding(.vertical, 10)
            }
            .frame(maxHeight: 300)
            .fixedSize(horizontal: false, vertical: true)
            .background(Theme.chrome, in: RoundedRectangle(cornerRadius: 9))
            ChoiceList(choices: choices, selected: $selected) {
                conversation.respond(to: request, .deny(message: "The user wants to keep planning.", interrupt: true))
            }
            Hints(items: ["↑↓ choose", "⏎ confirm", "esc keep planning"])
        }
    }

    private var choices: [Choice] {
        var list = [
            Choice(title: "Yes, and accept edits", detail: "Claude edits without asking.") { _ in approve("acceptEdits") },
            Choice(title: "Yes, and approve each edit") { _ in approve("default") },
        ]
        if conversation.autoModeAvailable {
            list.insert(Choice(title: "Yes, in auto mode") { _ in approve("auto") }, at: 1)
        }
        list.append(Choice(title: "No, keep planning", asksForText: true, placeholder: "Tell Claude what to change, then ⏎") { text in
            conversation.respond(to: request, .deny(message: text, interrupt: false))
        })
        return list
    }

    private func approve(_ mode: String) {
        conversation.respond(to: request, .allow(updatedPermissions: [["type": "setMode", "mode": mode, "destination": "session"]]))
        conversation.noteModeChange(mode)
    }
}

struct CardButton: ButtonStyle {
    var primary = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: primary ? .medium : .regular))
            .foregroundStyle(primary ? Color.white : Theme.text)
            .padding(.horizontal, primary ? 14 : 12).frame(height: 28)
            .background(primary ? Theme.accent : Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
}
