import SwiftUI
import UniformTypeIdentifiers

/// A conversation tab (Mono.dc.html): the transcript in a centred column up
/// to 760 pt, and under it the composer, or what Claude is waiting on. Full
/// width (View ▸ Full-Width Conversations): the transcript spans the window
/// like a terminal, and the composer is docked along the bottom.
struct ConversationView: View {
    @ObservedObject var conversation: Conversation
    let projectName: String
    var fork: ((ConversationItem) -> Void)? = nil
    var handoff: ((Provider, String?, ConversationItem?) -> Void)? = nil
    @ObservedObject private var appearance = Appearance.shared
    @State private var width: CGFloat = 10_000
    @State private var position = ScrollPosition(edge: .bottom)
    /// At the end of the transcript, so new output keeps it there.
    @State private var following = true
    @State private var userScrolling = false
    /// Until then, the view is scrolling itself (a prompt just sent): its
    /// moves don't say whether you left the end.
    @State private var selfScrollUntil = Date.distantPast

    private struct ScrollState: Equatable {
        /// How far the end is below what's showing.
        var toEnd: CGFloat
        var content: CGFloat
        var container: CGFloat
    }

    /// Full width when chosen, and when the pane is too narrow for the column.
    private var full: Bool { appearance.fullWidthConversations || width < Theme.column + 80 }
    /// The terminal's side margins, full width; the column's, otherwise.
    private var sideInset: CGFloat { full ? 20 : 40 }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if conversation.items.isEmpty {
                        if conversation.historyLoading {
                            Text("Loading the conversation…").foregroundStyle(Theme.faint).font(Theme.content).padding(.leading, 22)
                        } else {
                            EmptyConversation(projectName: projectName)
                        }
                    }
                    TranscriptView(conversation: conversation)
                }
                .textSelection(.enabled)
                .frame(maxWidth: full ? .infinity : Theme.column, alignment: .leading)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, sideInset)
                .padding(.top, 28)
                // Clear of the fade above the composer, at rest.
                .padding(.bottom, 12 + ComposerFade.height)
            }
            .defaultScrollAnchor(.bottom)
            .scrollPosition($position)
            .scrollIndicators(.automatic)
            // Follow the end: as the reply grows, or the composer does (a
            // quote added), stay at the end, as long as you're there.
            // Scrolling up stops following; scrolling back to the end
            // starts it again.
            .onScrollPhaseChange { _, phase in
                userScrolling = phase == .tracking || phase == .interacting || phase == .decelerating
            }
            .onScrollGeometryChange(for: ScrollState.self) { g in
                ScrollState(toEnd: g.contentSize.height - g.contentOffset.y - g.containerSize.height,
                            content: g.contentSize.height, container: g.containerSize.height)
            } action: { old, new in
                #if DEBUG
                if UserDefaults.standard.bool(forKey: "RapDebugScrollLog") {
                    NSLog("RapScroll toEnd=%.0f content=%.0f container=%.0f following=%d user=%d",
                          new.toEnd, new.content, new.container, following ? 1 : 0, userScrolling ? 1 : 0)
                }
                #endif
                let resized = new.content != old.content || new.container != old.container
                if userScrolling || (!resized && Date() >= selfScrollUntil) {
                    // You scrolled (or something scrolled it): follow if it's at the end.
                    following = new.toEnd < 30
                } else if resized && following {
                    position.scrollTo(edge: .bottom)
                }
            }
            // A prompt just sent: to the end, and follow the reply from there.
            .onChange(of: conversation.items.count) { old, new in
                guard new > old, let last = conversation.items.last, last.kind == .user else { return }
                following = true
                selfScrollUntil = Date().addingTimeInterval(0.5)
                DispatchQueue.main.async { withAnimation(.easeOut(duration: 0.2)) { position.scrollTo(edge: .bottom) } }
            }
            .onChange(of: conversation.revealItemID) { _, id in
                guard let id else { return }
                withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .center) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                    if conversation.revealItemID == id { withAnimation { conversation.revealItemID = nil } }
                }
            }
            }

            if full {
                // The status line, then the composer (or the request card) as
                // a box across the panel, set in from its edges by the panel's
                // own margin from the window.
                VStack(alignment: .leading, spacing: 0) {
                    StatusLine(conversation: conversation)
                        .padding(.horizontal, sideInset).padding(.bottom, 8)
                    Group {
                        if let request = conversation.requests.first {
                            RequestCard(conversation: conversation, request: request, projectName: projectName)
                        } else {
                            Composer(conversation: conversation, docked: true)
                        }
                    }
                    .padding(.horizontal, Theme.panelInset).padding(.bottom, Theme.panelInset)
                }
                .padding(.top, 4)
                .background { ComposerFade() }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    StatusLine(conversation: conversation)
                    if let request = conversation.requests.first {
                        RequestCard(conversation: conversation, request: request, projectName: projectName)
                    } else {
                        Composer(conversation: conversation)
                    }
                }
                .frame(maxWidth: Theme.column)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, sideInset)
                .padding(.top, 8)
                .padding(.bottom, 20)
                .background { ComposerFade() }
            }
        }
        .background(Theme.page)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .environment(\.colorScheme, .dark)
        .environment(\.forkAction, conversation.provider.capabilities.canFork ? fork : nil)
        .environment(\.handoffAction, handoff)
        .environment(\.fileRoot, conversation.cwd)
        .environment(\.selectionGroup, ObjectIdentifier(conversation))
    }
}

/// The page fading in behind the composer (as in Toasty): clear at the
/// top, solid by the composer, so text scrolling under it softly
/// disappears. Smoothstep, so no edge shows on bright text.
private struct ComposerFade: View {
    static let height: CGFloat = 28

    var body: some View {
        let stops = (0...8).map { i -> Gradient.Stop in
            let t = Double(i) / 8
            return .init(color: Theme.page.opacity(t * t * (3 - 2 * t)), location: t)
        }
        VStack(spacing: 0) {
            LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom).frame(height: Self.height)
            Theme.page
        }
        .padding(.top, -Self.height)
        .allowsHitTesting(false)
    }
}

private struct EmptyConversation: View {
    let projectName: String
    var body: some View {
        Text("New conversation in \(projectName)").foregroundStyle(Theme.faint).font(Theme.content)
            .padding(.leading, 22)
    }
}

/// While Claude works: "✻ Thinking… 12s · ↓ 1.2k tokens · esc to stop".
private struct StatusLine: View {
    @ObservedObject var conversation: Conversation

    var body: some View {
        if conversation.phase != .idle || conversation.status != nil || !conversation.backgroundTasks.isEmpty {
            HStack(spacing: 10) {
                if conversation.phase == .working || conversation.phase == .starting {
                    Working(conversation: conversation, activity: conversation.activity)
                } else if let status = conversation.status {
                    Text(status)
                }
                Spacer()
                if !conversation.backgroundTasks.isEmpty {
                    Menu {
                        ForEach(conversation.backgroundTasks) { t in
                            Button("Stop “\(t.description)”") { conversation.stopTask(t.id) }
                                .disabled(!conversation.provider.capabilities.contains(.stoppableTasks))
                        }
                    } label: {
                        Text("\(conversation.backgroundTasks.count) in background")
                    }
                    .menuStyle(.borderlessButton).fixedSize()
                }
            }
            .font(Theme.contentSmall)
            .foregroundStyle(Theme.faint)
            .padding(.leading, 2)
        }
    }

    private struct Working: View {
        @ObservedObject var conversation: Conversation
        @ObservedObject var activity: TurnActivity

        var body: some View {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                HStack(spacing: 6) {
                    Text("✻").foregroundStyle(Theme.attention)
                    Text(words)
                    if let started = conversation.turnStarted {
                        Text("· \(Int(context.date.timeIntervalSince(started)))s")
                    }
                    if activity.outputTokens > 0 { Text("· ↓ \(tokens)") }
                    if conversation.phase == .working && !conversation.needsInput { Text("· esc to stop") }
                }
            }
        }

        private var words: String {
            if conversation.phase == .starting { return "Starting \(conversation.provider.productName)…" }
            if conversation.needsInput { return "Waiting for you" }
            if let s = conversation.status { return s }
            switch activity.step {
            case .thinking: return "Thinking…"
            case .writing: return "Writing…"
            case .working: return "Working…"
            }
        }

        private var tokens: String {
            let t = activity.outputTokens
            return t < 1000 ? "\(t) tokens" : String(format: "%.1fk tokens", Double(t) / 1000)
        }
    }
}

/// How full the context window is: a small ring and the percentage, in
/// the composer's row. Orange from 80%, when compaction is near.
private struct ContextUsage: View {
    let percent: Double

    var body: some View {
        let full = min(max(percent / 100, 0), 1)
        let tint = percent >= 80 ? Theme.attention : Theme.secondary
        HStack(spacing: 5) {
            ZStack {
                Circle().stroke(Color.white.opacity(0.12), lineWidth: 2)
                Circle().trim(from: 0, to: full).stroke(tint, style: .init(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 11, height: 11)
            Text("\(Int(percent.rounded()))%").font(Theme.small.monospacedDigit()).foregroundStyle(tint)
        }
        .help("Context used: \(Int(percent.rounded()))% of the model's window. Claude Code compacts the conversation when it's nearly full (/compact does it now).")
    }
}

/// The `/` menu over the composer: the agent's commands matching what's
/// typed, each with its arguments and what it does. ↑↓ move, Tab fills one
/// in, ⏎ runs it (or fills it in when it takes arguments), Esc closes.
private struct SlashMenu: View {
    let commands: [AgentInfo.Command]
    let highlighted: Int
    /// The agent has started (its commands are known).
    let started: Bool
    /// The program's name, for the note before it starts.
    let agent: String
    let choose: (AgentInfo.Command) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if commands.isEmpty {
                Text(started ? "No matching commands" : "Commands appear once \(agent) starts")
                    .font(Theme.small).foregroundStyle(Theme.secondary)
                    .padding(.horizontal, 10).frame(height: 28)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 1) {
                            ForEach(Array(commands.enumerated()), id: \.offset) { i, c in
                                row(c, lit: i == highlighted).id(i)
                            }
                        }
                    }
                    .frame(maxHeight: 8 * 30)
                    .fixedSize(horizontal: false, vertical: true)
                    .onChange(of: highlighted) { _, i in proxy.scrollTo(i) }
                }
            }
        }
        .padding(4)
        .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
    }

    private func row(_ c: AgentInfo.Command, lit: Bool) -> some View {
        Button { choose(c) } label: {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Text("/" + c.name).font(Theme.content).foregroundStyle(lit ? Color.white : Theme.text)
                    if !c.argumentHint.isEmpty {
                        Text(c.argumentHint).font(Theme.contentSmall).foregroundStyle(lit ? .white.opacity(0.7) : Theme.faint)
                            .frame(maxWidth: 280, alignment: .leading)
                    }
                }
                .layoutPriority(1)
                Text(c.detail).font(Theme.small).foregroundStyle(lit ? .white.opacity(0.8) : Theme.secondary)
                Spacer(minLength: 0)
            }
            .lineLimit(1).truncationMode(.tail)
            .padding(.horizontal, 10)
            .frame(height: 29)
            .background(lit ? Theme.accent : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The composer: a blue ❯ before the field; under it the hints, the mode
/// and model menus, attach, and send (or stop, while Claude works).
struct Composer: View {
    @ObservedObject var conversation: Conversation
    /// Full width: a box across the panel (the margins are the caller's).
    var docked = false
    @FocusState private var focused: Bool
    @State private var dropping = false
    /// The slash menu's highlighted row, and the draft Esc closed it for.
    @State private var slashIndex = 0
    @State private var slashDismissed: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let matches = slashMatches {
                SlashMenu(commands: matches, highlighted: min(slashIndex, max(matches.count - 1, 0)),
                          started: conversation.isReady || !conversation.commands.isEmpty,
                          agent: conversation.provider.productName) { complete($0) }
            }
            if !conversation.quotes.isEmpty { ComposerQuotes(conversation: conversation) }
            if !conversation.attachments.isEmpty { attachments }
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("❯").foregroundStyle(Theme.accent).font(Theme.content)
                TextField("", text: $conversation.draft, prompt: placeholder, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(Theme.content)
                    .foregroundStyle(Theme.text)
                    .lineLimit(1...12)
                    .focused($focused)
                    .onSubmit { conversation.submit() }
                    // ⇧⏎: a new line where the caret is, rather than send.
                    .onKeyPress(.return, phases: .down) { press in
                        if press.modifiers.isEmpty, let m = slashMatches, !m.isEmpty {
                            complete(m[min(slashIndex, m.count - 1)], run: true)
                            return .handled
                        }
                        guard press.modifiers.contains(.shift) else { return .ignored }
                        if let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isFieldEditor {
                            editor.insertNewlineIgnoringFieldEditor(nil)
                        } else {
                            conversation.draft += "\n"
                        }
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        guard let m = slashMatches, !m.isEmpty else { return .ignored }
                        slashIndex = (min(slashIndex, m.count - 1) - 1 + m.count) % m.count
                        return .handled
                    }
                    .onKeyPress(.downArrow) {
                        guard let m = slashMatches, !m.isEmpty else { return .ignored }
                        slashIndex = (min(slashIndex, m.count - 1) + 1) % m.count
                        return .handled
                    }
                    .onKeyPress(.escape) {
                        if slashMatches != nil { slashDismissed = conversation.draft; return .handled }
                        guard conversation.phase == .working else { return .ignored }
                        conversation.interrupt()
                        return .handled
                    }
                    .onKeyPress(.tab, phases: .down) { press in
                        if press.modifiers.contains(.shift) {
                            conversation.cyclePermissionMode()
                            return .handled
                        }
                        if press.modifiers.isEmpty, let m = slashMatches, !m.isEmpty {
                            complete(m[min(slashIndex, m.count - 1)])
                            return .handled
                        }
                        // Tab takes the suggestion, the caret at its end.
                        guard press.modifiers.isEmpty, suggestion != nil else { return .ignored }
                        conversation.acceptSuggestion()
                        DispatchQueue.main.async {
                            (NSApp.keyWindow?.firstResponder as? NSTextView)?.moveToEndOfDocument(nil)
                        }
                        return .handled
                    }
                    .onPasteCommand(of: [.image, .fileURL]) { providers in load(providers) }
            }
            HStack(spacing: 4) {
                // No key hints: the controls' tooltips name their keys.
                if can(.contextUsage), let p = conversation.contextPercent { ContextUsage(percent: p) }
                Spacer()
                if can(.remoteControl), conversation.remoteControlAvailable { RemoteControlMenu(conversation: conversation) }
                if can(.modes) { ModeMenu(conversation: conversation) }
                ModelMenu(conversation: conversation)
                if can(.effort), let m = conversation.currentModel, !m.efforts.isEmpty { EffortMenu(conversation: conversation, model: m) }
                if can(.images) { Button(action: attach) {
                    Image(systemName: "paperclip").font(.system(size: 13)).foregroundStyle(Theme.secondary)
                        .frame(width: 28, height: 28).contentShape(Rectangle())
                }
                .buttonStyle(HoverFill())
                .help("Attach Images (or paste one with ⌘V)") }
                sendButton
            }
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(Theme.secondary)
            .padding(.leading, 16)
        }
        .modifier(ComposerChrome(docked: docked, dropping: dropping))
        .onDrop(of: [.image, .fileURL], isTargeted: $dropping) { load($0); return true }
        .onAppear { focused = true }
        .onChange(of: conversation.composerFocus) { focused = true }
        .onChange(of: conversation.draft) { slashIndex = 0 }
    }

    // MARK: Slash commands

    /// While the draft is a `/` and the start of a command's name (no space
    /// yet): the commands it matches, names starting with it first. Nil
    /// when the menu isn't showing.
    private var slashMatches: [AgentInfo.Command]? {
        let d = conversation.draft
        guard can(.slashCommands), d.hasPrefix("/"), !d.contains(where: \.isWhitespace), d != slashDismissed else { return nil }
        let q = d.dropFirst().lowercased()
        let all = conversation.commands
        let starts = all.filter { $0.name.lowercased().hasPrefix(q) }
        let contains = q.isEmpty ? [] : all.filter { !$0.name.lowercased().hasPrefix(q) && $0.name.lowercased().contains(q) }
        return starts + contains
    }

    /// Fills in a command. With ⏎, one that takes no arguments is sent.
    private func complete(_ c: AgentInfo.Command, run: Bool = false) {
        if run && c.argumentHint.isEmpty {
            conversation.draft = "/" + c.name
            conversation.submit()
            return
        }
        conversation.draft = "/" + c.name + " "
        DispatchQueue.main.async {
            (NSApp.keyWindow?.firstResponder as? NSTextView)?.moveToEndOfDocument(nil)
        }
    }

    /// Claude Code's guess at the next prompt, while the composer is empty
    /// and Claude is idle (not with quotes waiting to go).
    private var suggestion: String? {
        guard can(.promptSuggestions), conversation.draft.isEmpty, conversation.phase == .idle,
              conversation.requests.isEmpty, conversation.quotes.isEmpty else { return nil }
        return conversation.suggestion
    }

    /// The suggestion, ghosted, with Tab to take it; otherwise the usual hint.
    private var placeholder: Text {
        if let suggestion {
            let hint = Text("   ⇥ tab").foregroundStyle(Theme.faint.opacity(0.6))
            return Text("\(Text(suggestion).foregroundStyle(Theme.faint))\(hint)")
        }
        let commands = can(.slashCommands) ? ", or type / for commands" : ""
        return Text("Ask \(conversation.provider.agentName) to make changes\(commands)").foregroundStyle(Theme.faint)
    }

    private func can(_ c: AgentCapabilities) -> Bool { conversation.provider.capabilities.contains(c) }

    private var canSend: Bool {
        !conversation.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !conversation.attachments.isEmpty || !conversation.quotes.isEmpty
    }



    @ViewBuilder private var sendButton: some View {
        if conversation.phase == .working && !canSend {
            Button { conversation.interrupt() } label: {
                RoundedRectangle(cornerRadius: 2).fill(Theme.text).frame(width: 9, height: 9)
                    .frame(width: 26, height: 26)
                    .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain).help("Stop (esc)")
        } else {
            Button { conversation.submit() } label: {
                Image(systemName: "arrow.up").font(.system(size: 12, weight: .bold))
                    .foregroundStyle(canSend ? Color.white : Theme.secondary)
                    .frame(width: 26, height: 26)
                    .background(canSend ? Theme.accent : Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain).disabled(!canSend).help("Send (⏎)")
        }
    }

    private var attachments: some View {
        HStack(spacing: 8) {
            ForEach(Array(conversation.attachments.enumerated()), id: \.offset) { i, image in
                Image(nsImage: image).resizable().scaledToFill().frame(width: 48, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .imagePreview(image)
                    .overlay(alignment: .topTrailing) {
                        Button { conversation.attachments.remove(at: i) } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.white, .black.opacity(0.6))
                        }
                        .buttonStyle(.plain).offset(x: 5, y: -5)
                    }
            }
        }
        .padding(.leading, 20)
    }

    private func attach() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        conversation.attachments += panel.urls.compactMap(NSImage.init(contentsOf:))
    }

    private func load(_ providers: [NSItemProvider]) {
        for p in providers {
            if p.canLoadObject(ofClass: NSImage.self) {
                _ = p.loadObject(ofClass: NSImage.self) { image, _ in
                    guard let image = image as? NSImage else { return }
                    nonisolated(unsafe) let img = image
                    DispatchQueue.main.async { MainActor.assumeIsolated { conversation.attachments.append(img) } }
                }
            }
        }
    }
}

/// The permission mode, coloured by mode (colour for meaning).
private struct ModeMenu: View {
    @ObservedObject var conversation: Conversation

    /// The provider's colour for a mode.
    static func color(_ mode: AgentMode) -> Color { mode.color.map { Color(hex: $0) } ?? Theme.secondary }

    var body: some View {
        let current = conversation.mode(conversation.permissionMode)
        ChoiceMenuButton(title: "Permission mode", hint: "⇧⇥", width: 290) {
            conversation.menuModes.map { mode in
                MenuChoice(id: mode.id, title: mode.name, detail: mode.detail,
                           checked: mode.id == conversation.permissionMode, dot: Self.color(mode)) {
                    conversation.setPermissionMode(mode.id)
                }
            }
        } label: {
            Text(current.name).font(.system(size: 12))
                .foregroundStyle(Self.color(current))
                .padding(.horizontal, 8)
                .frame(height: 28)
                .contentShape(Rectangle())
        }
        .fixedSize()
        .help("Permission mode (⇧⇥)")
    }
}

/// Remote Control (as /remote-control in the CLI): continue this
/// conversation from claude.ai or the Claude app. A phone: grey while off,
/// blue while on, orange if it couldn't start.
private struct RemoteControlMenu: View {
    @ObservedObject var conversation: Conversation

    var body: some View {
        let state = conversation.remoteControl
        ChoiceMenuButton(title: "Remote Control", width: 300) { choices } label: {
            Image(systemName: "iphone.radiowaves.left.and.right")
                .font(.system(size: 12))
                .foregroundStyle(color(state))
                .opacity(state == .connecting ? 0.6 : 1)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .fixedSize()
        .help(help(state))
    }

    private var choices: [MenuChoice] {
        let c = conversation
        switch c.remoteControl {
        case .off:
            return [MenuChoice(id: "on", title: "Turn On", detail: "Continue this conversation from claude.ai or the Claude app") {
                c.setRemoteControl(true)
            }]
        case .connecting:
            return [MenuChoice(id: "state", title: "Connecting…", enabled: false),
                    MenuChoice(id: "off", title: "Turn Off") { c.setRemoteControl(false) }]
        case .on(let url):
            var list = [MenuChoice(id: "state", title: "On: continue this conversation from claude.ai or the Claude app", enabled: false)]
            if let url {
                list.append(MenuChoice(id: "open", title: "Open in Browser") { NSWorkspace.shared.open(url) })
                list.append(MenuChoice(id: "copy", title: "Copy Link") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(url.absoluteString, forType: .string)
                })
            }
            list.append(.divider("d"))
            list.append(MenuChoice(id: "off", title: "Turn Off") { c.setRemoteControl(false) })
            return list
        case .failed(let why):
            return [MenuChoice(id: "state", title: "Couldn’t start: \(why)", enabled: false),
                    MenuChoice(id: "retry", title: "Try Again") { c.setRemoteControl(true) }]
        }
    }

    private func color(_ state: Conversation.RemoteControl) -> Color {
        switch state {
        case .on: Theme.accent
        case .failed: Theme.attention
        case .off, .connecting: Theme.secondary
        }
    }

    private func help(_ state: Conversation.RemoteControl) -> String {
        switch state {
        case .off: "Remote Control: continue this conversation from claude.ai or the Claude app"
        case .connecting: "Remote Control: connecting…"
        case .on: "Remote Control is on: continue this conversation from claude.ai or the Claude app"
        case .failed(let why): "Remote Control couldn’t start: \(why)"
        }
    }
}

/// The model menu, from Claude Code's own list (what /model offers).
private struct ModelMenu: View {
    @ObservedObject var conversation: Conversation
    @Environment(\.handoffAction) private var handoff
    @ObservedObject private var status = AgentStatus.shared

    var body: some View {
        ChoiceMenuButton(title: "Model", width: 300) {
            if conversation.models.isEmpty {
                return [MenuChoice(id: "starting", title: "Starting \(conversation.provider.productName)…", enabled: false)]
            }
            var list = conversation.models.map { m in
                MenuChoice(id: m.value, title: m.name, detail: m.detail.isEmpty ? nil : m.detail,
                           checked: m.value == conversation.currentModel?.value) {
                    conversation.setModel(m.value)
                }
            }
            // Another agent's models: a new tab, the conversation carried over (P4).
            if let handoff {
                for p in status.offered where p.id != conversation.provider.id {
                    list.append(.divider("d-\(p.id)"))
                    list.append(MenuChoice(id: "h-\(p.id)", title: "Continue in a new tab with \(p.agentName)", enabled: false))
                    let models = ModelCatalog.models(p.id)
                    if models.isEmpty {
                        list.append(MenuChoice(id: "to-\(p.id)", title: "\(p.productName)’s default model") { handoff(p, nil, nil) })
                    } else {
                        for m in models {
                            list.append(MenuChoice(id: "to-\(p.id)-\(m.value)", title: m.name, detail: m.detail.isEmpty ? nil : m.detail) {
                                handoff(p, m.value, nil)
                            })
                        }
                    }
                }
            }
            return list
        } label: {
            HStack(spacing: 4) {
                Text(conversation.modelName ?? "Model")
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
            }
            .font(.system(size: 12))
            .foregroundStyle(Theme.secondary)
            .padding(.horizontal, 8)
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .fixedSize()
        .help("Model")
    }
}

/// Reasoning effort (Codex's), beside the model: the levels the model takes,
/// its default marked. Applies from the next turn.
private struct EffortMenu: View {
    @ObservedObject var conversation: Conversation
    let model: AgentInfo.Model

    static func label(_ e: String) -> String {
        switch e {
        case "xhigh": "Extra high"
        default: e.prefix(1).uppercased() + e.dropFirst()
        }
    }

    var body: some View {
        let current = conversation.effectiveEffort
        ChoiceMenuButton(title: "Reasoning effort", width: 240) {
            model.efforts.map { e in
                MenuChoice(id: e, title: Self.label(e), detail: e == model.defaultEffort ? "\(model.name)’s default" : nil,
                           checked: e == current) {
                    conversation.setEffort(e == model.defaultEffort ? nil : e)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "gauge.with.dots.needle.33percent").font(.system(size: 11))
                Text(current.map(Self.label) ?? "Effort")
            }
            .font(.system(size: 12))
            .foregroundStyle(Theme.secondary)
            .padding(.horizontal, 8)
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .fixedSize()
        .help("Reasoning effort (from the next turn)")
    }
}

/// The composer's frame: the same rounded field-coloured box in the column
/// and full width; full width it spans the panel.
private struct ComposerChrome: ViewModifier {
    let docked: Bool
    let dropping: Bool

    func body(content: Content) -> some View {
        content
            .padding(.top, 12).padding(.bottom, 8).padding(.leading, 14).padding(.trailing, 10)
            .frame(maxWidth: docked ? .infinity : nil, alignment: .leading)
            .background(Theme.field, in: RoundedRectangle(cornerRadius: Theme.panelRadius))
            .overlay(RoundedRectangle(cornerRadius: Theme.panelRadius)
                .strokeBorder(dropping ? Theme.accent : Theme.hairline, lineWidth: dropping ? 1 : 0.5))
    }
}
