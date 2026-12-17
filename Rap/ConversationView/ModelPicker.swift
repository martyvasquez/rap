import SwiftUI

/// What the picker asks of its tab: the agent changed before anything was
/// sent (the tab simply becomes that agent's), or after (a new tab, the
/// conversation carried over: P4).
struct ModelPickerActions {
    var switchAgent: ((Provider, _ model: String?, _ effort: String?) -> Void)?
    var handoff: ((Provider, _ model: String?, ConversationItem?) -> Void)?
}

/// The composer's model button: "Opus 5.5 · Medium". Opens the picker.
struct ModelPickerButton: View {
    @ObservedObject var conversation: Conversation
    let actions: ModelPickerActions
    @State private var anchor = AnchorRef()
    @State private var open = false
    private let key = "modelPicker"

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 5) {
                AgentGlyph(provider: conversation.provider, size: 12)
                Text(label)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
            }
            .font(.system(size: 12))
            .foregroundStyle(Theme.secondary)
            .padding(.horizontal, 8)
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(open ? Theme.activeTab : .clear, in: RoundedRectangle(cornerRadius: Theme.controlRadius))
        .background(AnchorView(ref: anchor))
        .fixedSize()
        .help("Agent, model and reasoning")
    }

    private var label: String {
        let model = conversation.modelName ?? conversation.provider.agentName
        guard conversation.provider.capabilities.contains(.effort), let e = conversation.effectiveEffort,
              conversation.currentModel?.efforts.isEmpty == false else { return model }
        return "\(model) · \(ModelPicker.effortLabel(e))"
    }

    private func toggle() {
        let panel = FloatingPanel.shared
        if panel.owner == AnyHashable(key) { panel.close(); return }
        if panel.justClosed(by: key) { return }
        guard let view = anchor.view, let window = view.window else { return }
        let rect = view.convert(view.bounds, to: nil)
        let room = window.frame.height - Theme.titleBarHeight - rect.maxY - 20
        let picker = ModelPicker(conversation: conversation, actions: actions, maxHeight: min(420, max(220, room)))
        panel.show(picker, in: window, above: rect, width: ModelPicker.width, owner: key) { open = false }
        open = true
    }
}

/// Agent, model and reasoning in one panel (after the reference Marty
/// showed, 2026-12-17): the agents down the left, the chosen agent's models
/// in the middle (search, ⌘1…⌘9, "Show more"), the highlighted model's
/// reasoning levels on the right. Choosing another agent before the first
/// prompt switches the tab; after it, continues in a new tab. Keys: ←/→
/// between the columns, ↑/↓ within one, ⇥/⇧⇥ the next agent, ⏎ to choose.
struct ModelPicker: View {
    @ObservedObject var conversation: Conversation
    let actions: ModelPickerActions
    let maxHeight: CGFloat
    @ObservedObject private var status = AgentStatus.shared

    static let width: CGFloat = 640
    /// Models shown before "Show more".
    static let shortList = 5

    @State private var agentID: String = ""
    @State private var search = ""
    @State private var highlighted: String?
    @State private var expanded = false
    @FocusState private var searchFocused: Bool
    /// Where the arrow keys are: ←/→ move between the columns.
    enum Column { case agents, models, reasoning }
    @State private var column: Column = .models
    @State private var highlightedEffort: String?

    private var agents: [Provider] {
        let offered = status.offered
        return offered.contains(where: { $0.id == conversation.provider.id }) ? offered : [conversation.provider] + offered
    }
    private var agent: Provider { agents.first { $0.id == agentID } ?? conversation.provider }
    private var isCurrentAgent: Bool { agent.id == conversation.provider.id }
    /// Something was sent: another agent means a new tab.
    private var started: Bool { conversation.items.contains { $0.kind == .user && !$0.carried } }

    private var allModels: [AgentInfo.Model] {
        isCurrentAgent ? conversation.models : ModelCatalog.models(agent.id)
    }
    private var models: [AgentInfo.Model] {
        let q = search.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty {
            return allModels.filter { $0.name.localizedCaseInsensitiveContains(q) || $0.value.localizedCaseInsensitiveContains(q) }
        }
        return expanded ? allModels : Array(allModels.prefix(Self.shortList))
    }
    private var highlightedModel: AgentInfo.Model? {
        models.first { $0.value == highlighted } ?? (isCurrentAgent ? conversation.currentModel : models.first(where: \.isDefault) ?? models.first)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                rail
                Rectangle().fill(Theme.separator).frame(width: 0.5)
                modelList
                Rectangle().fill(Theme.separator).frame(width: 0.5)
                reasoning
            }
            .frame(height: maxHeight - 44)
            Rectangle().fill(Theme.separator).frame(height: 0.5)
            footer
        }
        .onAppear {
            agentID = conversation.provider.id
            highlighted = conversation.currentModel?.value
            searchFocused = true
        }
    }

    // MARK: Agents

    private var rail: some View {
        VStack(spacing: 6) {
            ForEach(agents, id: \.id) { p in
                Button { select(p) } label: {
                    AgentGlyph(provider: p, size: 18)
                        .frame(width: 34, height: 34)
                        .background(p.id == agent.id ? Theme.pillOpen : .clear, in: RoundedRectangle(cornerRadius: 8))
                        .overlay {
                            if p.id == agent.id, column == .agents {
                                RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.secondary.opacity(0.6), lineWidth: 1)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(p.productName)
            }
            Spacer()
        }
        .padding(.vertical, 10)
        .frame(width: 52)
    }

    // MARK: Models

    private var modelList: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(Theme.secondary)
                TextField("", text: $search, prompt: Text("Search \(agent.agentName) models…").foregroundStyle(Theme.faint))
                    .textFieldStyle(.plain).font(Theme.control).foregroundStyle(Theme.text)
                    .focused($searchFocused)
                    .onKeyPress(.downArrow) { step(1); return .handled }
                    .onKeyPress(.upArrow) { step(-1); return .handled }
                    .onKeyPress(.leftArrow) { across(-1) }
                    .onKeyPress(.rightArrow) { across(1) }
                    .onKeyPress(.tab, phases: .down) { press in
                        nextAgent(press.modifiers.contains(.shift) ? -1 : 1)
                        return .handled
                    }
                    .onChange(of: search) { if !search.isEmpty { column = .models } }
                    .onKeyPress(characters: .decimalDigits, phases: .down) { press in
                        guard press.modifiers.contains(.command), let n = Int(press.characters), n >= 1, n <= models.count else {
                            return .ignored
                        }
                        choose(models[n - 1], effort: nil)
                        return .handled
                    }
                    .onSubmit {
                        guard let m = highlightedModel else { return choose(nil, effort: nil) }
                        choose(m, effort: column == .reasoning ? highlightedEffort : nil)
                    }
            }
            .padding(.horizontal, 10).frame(height: 30)
            .background(Theme.filterField, in: RoundedRectangle(cornerRadius: 8))
            .padding(.bottom, 4)
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    if allModels.isEmpty {
                        defaultModelRow
                    }
                    ForEach(Array(models.enumerated()), id: \.element.value) { i, m in modelRow(m, number: i + 1) }
                    if search.isEmpty, !expanded, allModels.count > Self.shortList {
                        Button { expanded = true } label: {
                            Text("Show \(allModels.count - Self.shortList) more").font(Theme.control).foregroundStyle(Theme.secondary)
                                .padding(.horizontal, 10).frame(height: 28).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding(10)
        .frame(maxWidth: .infinity)
    }

    private func modelRow(_ m: AgentInfo.Model, number: Int) -> some View {
        let current = isCurrentAgent && m.value == conversation.currentModel?.value
        let lit = m.value == highlightedModel?.value
        return Button { choose(m, effort: nil) } label: {
            HStack(spacing: 8) {
                AgentGlyph(provider: agent, size: 13)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(m.name).font(current ? Theme.controlMedium : Theme.control).foregroundStyle(Theme.text)
                        if current { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.accent) }
                    }
                    if !m.detail.isEmpty {
                        Text(m.detail).font(.system(size: 11)).foregroundStyle(Theme.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 6)
                if number <= 9 { Text("⌘\(number)").font(Theme.shortcut).foregroundStyle(Theme.faint) }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .frame(minHeight: 30)
            .background(lit ? Theme.hover.opacity(column == .models ? 1 : 0.5) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { if $0 { highlighted = m.value } }
    }

    /// An agent that hasn't run here yet: its own default.
    private var defaultModelRow: some View {
        Button { choose(nil, effort: nil) } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(agent.productName)’s default model").font(Theme.control).foregroundStyle(Theme.text)
                Text("Its models show here once it has run").font(.system(size: 11)).foregroundStyle(Theme.secondary)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.hover, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Reasoning

    private var reasoning: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("Reasoning").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.secondary)
                Spacer()
                if let m = highlightedModel { Text(m.name).font(.system(size: 11)).foregroundStyle(Theme.faint).lineLimit(1) }
            }
            .frame(height: 30)
            if let m = highlightedModel, !m.efforts.isEmpty, agent.capabilities.contains(.effort) {
                let inForce = inForce(m)
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(m.efforts, id: \.self) { e in
                            Button { choose(m, effort: e) } label: {
                                HStack {
                                    Text(Self.effortLabel(e)).font(Theme.control).foregroundStyle(Theme.text)
                                    if e == m.defaultEffort { Text("default").font(.system(size: 10)).foregroundStyle(Theme.faint) }
                                    Spacer()
                                    if e == inForce {
                                        Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.accent)
                                    }
                                }
                                .padding(.horizontal, 10).frame(height: 30)
                                .background(column == .reasoning && e == highlightedEffort ? Theme.hover : .clear,
                                            in: RoundedRectangle(cornerRadius: 8))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(RowStyle())
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
            } else {
                Text("No reasoning levels to choose for this model.").font(.system(size: 11)).foregroundStyle(Theme.faint)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(width: 200)
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 6) {
            if isCurrentAgent {
                Text("↑↓ choose · ←→ agents, models, reasoning · ⇥ next agent · ⏎ select · ⌘1–⌘9").foregroundStyle(Theme.faint)
            } else if started {
                Image(systemName: "arrow.turn.down.right").foregroundStyle(Theme.secondary)
                Text("Continues with \(agent.agentName) in a new tab, the conversation carried over as text")
                    .foregroundStyle(Theme.secondary)
            } else {
                Image(systemName: "arrow.left.arrow.right").foregroundStyle(Theme.secondary)
                Text("This tab switches to \(agent.agentName) (nothing has been sent yet)").foregroundStyle(Theme.secondary)
            }
            Spacer()
        }
        .font(.system(size: 11))
        .padding(.horizontal, 14)
        .frame(height: 44)
    }

    // MARK: Choosing

    /// The level ticked for a model: the conversation's if it's the one in
    /// use, else the model's default.
    private func inForce(_ m: AgentInfo.Model) -> String? {
        isCurrentAgent && m.value == conversation.currentModel?.value ? conversation.effectiveEffort : m.defaultEffort
    }

    private func select(_ p: Provider) {
        agentID = p.id
        search = ""
        expanded = false
        highlighted = p.id == conversation.provider.id ? conversation.currentModel?.value : nil
        if column == .reasoning { column = .models }
    }

    private func nextAgent(_ step: Int) {
        guard let i = agents.firstIndex(where: { $0.id == agent.id }), !agents.isEmpty else { return }
        select(agents[(i + step + agents.count) % agents.count])
    }

    /// ↑/↓ in the column the keys are in.
    private func step(_ n: Int) {
        switch column {
        case .agents:
            if let i = agents.firstIndex(where: { $0.id == agent.id }) {
                select(agents[min(max(i + n, 0), agents.count - 1)])
            }
        case .models: move(n)
        case .reasoning:
            guard let levels = highlightedModel?.efforts, !levels.isEmpty else { return }
            let i = levels.firstIndex { $0 == highlightedEffort } ?? (n > 0 ? -1 : levels.count)
            highlightedEffort = levels[min(max(i + n, 0), levels.count - 1)]
        }
    }

    /// ←/→ between the columns; while a search is typed they move the cursor.
    private func across(_ n: Int) -> KeyPress.Result {
        guard search.isEmpty else { return .ignored }
        switch (column, n) {
        case (.models, -1): column = .agents
        case (.reasoning, -1): column = .models
        case (.agents, 1): column = .models
        case (.models, 1):
            guard let m = highlightedModel, !m.efforts.isEmpty, agent.capabilities.contains(.effort) else { return .handled }
            highlightedEffort = inForce(m) ?? m.efforts.first
            column = .reasoning
        default: break
        }
        return .handled
    }

    private func move(_ step: Int) {
        let list = models
        guard !list.isEmpty else { return }
        let i = list.firstIndex { $0.value == highlightedModel?.value } ?? (step > 0 ? -1 : list.count)
        highlighted = list[min(max(i + step, 0), list.count - 1)].value
    }

    /// A model (nil: the agent's default) and, if picked, a reasoning level.
    private func choose(_ m: AgentInfo.Model?, effort e: String?) {
        FloatingPanel.shared.close()
        // Remembered for "New conversations start with: the last one chosen".
        let model = m?.value ?? (isCurrentAgent ? conversation.currentModel?.value : nil)
        let sameModel = isCurrentAgent && model == conversation.currentModel?.value
        NewConversationDefaults.remember(providerID: agent.id, model: model,
                                         effort: e ?? (sameModel ? conversation.effort : nil))
        if isCurrentAgent {
            if let m, m.value != conversation.currentModel?.value { conversation.setModel(m.value) }
            if let e { conversation.setEffort(e == m?.defaultEffort ? nil : e) }
        } else if started {
            actions.handoff?(agent, m?.value, nil)
        } else {
            actions.switchAgent?(agent, m?.value, e)
        }
    }

    static func effortLabel(_ e: String) -> String {
        switch e {
        case "xhigh": "Extra high"
        default: e.prefix(1).uppercased() + e.dropFirst()
        }
    }
}

/// An agent's mark: Claude's logo (Anthropic's published SVG, its own
/// orange), OpenAI's for Codex (one colour, the text's) and Antigravity's
/// (the PNG from antigravity.google, cropped to the mark; Google publishes
/// it only as a gradient picture) and Grok's (one colour, from T3 Code's
/// model picker); a letter for any other. Marty chose the
/// real marks (2026-12-17), knowing the companies' guidelines ask for
/// permission first.
struct AgentGlyph: View {
    let provider: Provider
    var size: CGFloat = 14

    var body: some View {
        switch provider.id {
        case "claude":
            Image("ClaudeLogo").resizable().interpolation(.high).scaledToFit()
                .frame(width: size * 0.9, height: size * 0.9).frame(width: size, height: size)
        case "codex":
            Image("OpenAILogo").resizable().renderingMode(.template).interpolation(.high).scaledToFit()
                .foregroundStyle(Theme.text)
                .frame(width: size * 0.95, height: size * 0.95).frame(width: size, height: size)
        case "grok":
            Image("GrokLogo").resizable().renderingMode(.template).interpolation(.high).scaledToFit()
                .foregroundStyle(Theme.text)
                .frame(width: size * 0.9, height: size * 0.9).frame(width: size, height: size)
        case "antigravity":
            Image("AntigravityLogo").resizable().interpolation(.high).scaledToFit()
                .frame(width: size * 0.95, height: size * 0.95).frame(width: size, height: size)
        default:
            Text(String(provider.agentName.prefix(1))).font(.system(size: size * 0.7, weight: .semibold)).foregroundStyle(Theme.text)
                .frame(width: size, height: size)
        }
    }
}
