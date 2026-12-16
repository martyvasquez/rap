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
    @ObservedObject private var appearance = Appearance.shared

    private var full: Bool { appearance.fullWidthConversations }
    /// The terminal's side margins, full width; the column's, otherwise.
    private var sideInset: CGFloat { full ? 20 : 40 }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if conversation.items.isEmpty { EmptyConversation(projectName: projectName) }
                    TranscriptView(conversation: conversation)
                }
                .textSelection(.enabled)
                .frame(maxWidth: full ? .infinity : Theme.column, alignment: .leading)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, sideInset)
                .padding(.top, 28)
                .padding(.bottom, 12)
            }
            .defaultScrollAnchor(.bottom)
            // Stay at the end when the composer grows (a quote added) or
            // the reply grows, as long as you were at the end.
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
            .scrollIndicators(.automatic)
            // A prompt just sent: show it at the bottom, whatever else moved.
            .onChange(of: conversation.items.count) { old, new in
                guard new > old, let last = conversation.items.last, last.kind == .user else { return }
                DispatchQueue.main.async { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(last.id, anchor: .bottom) } }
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
                // Docked: the status line, then the prompt across the window
                // under a hairline, like a terminal's last line.
                VStack(alignment: .leading, spacing: 0) {
                    StatusLine(conversation: conversation)
                        .padding(.horizontal, sideInset).padding(.bottom, 8)
                    if let request = conversation.requests.first {
                        RequestCard(conversation: conversation, request: request, projectName: projectName)
                            .padding(.horizontal, sideInset).padding(.bottom, 16)
                    } else {
                        Rectangle().fill(Theme.hairline).frame(height: 0.5)
                        Composer(conversation: conversation, docked: true)
                    }
                }
                .padding(.top, 4)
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
            }
        }
        .background(Theme.page)
        .environment(\.colorScheme, .dark)
        .environment(\.forkAction, fork)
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
            if conversation.phase == .starting { return "Starting Claude Code…" }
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

/// The composer: a blue ❯ before the field; under it the hints, the mode
/// and model menus, attach, and send (or stop, while Claude works).
struct Composer: View {
    @ObservedObject var conversation: Conversation
    /// Full width: no box; the prompt runs across the window's bottom, with
    /// the terminal's margins, on a faintly raised band.
    var docked = false
    @FocusState private var focused: Bool
    @State private var dropping = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !conversation.quotes.isEmpty { ComposerQuotes(conversation: conversation) }
            if !conversation.attachments.isEmpty { attachments }
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("❯").foregroundStyle(Theme.accent).font(Theme.content)
                TextField("", text: $conversation.draft,
                          prompt: Text("Ask Claude to make changes, or type / for commands").foregroundStyle(Theme.faint),
                          axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(Theme.content)
                    .foregroundStyle(Theme.text)
                    .lineLimit(1...12)
                    .focused($focused)
                    .onSubmit { conversation.submit() }
                    .onKeyPress(.escape) {
                        guard conversation.phase == .working else { return .ignored }
                        conversation.interrupt()
                        return .handled
                    }
                    .onKeyPress(.tab, phases: .down) { press in
                        guard press.modifiers.contains(.shift) else { return .ignored }
                        conversation.cyclePermissionMode()
                        return .handled
                    }
                    .onPasteCommand(of: [.image, .fileURL]) { providers in load(providers) }
            }
            HStack(spacing: 4) {
                Text("⏎ send")
                Text("⌥⏎ new line").padding(.leading, 12)
                Text("⇧⇥ mode").padding(.leading, 12)
                Spacer()
                ModeMenu(conversation: conversation)
                ModelMenu(conversation: conversation)
                Button(action: attach) {
                    Image(systemName: "paperclip").font(.system(size: 13)).foregroundStyle(Theme.secondary)
                        .frame(width: 28, height: 28).contentShape(Rectangle())
                }
                .buttonStyle(HoverFill())
                .help("Attach Images (or paste one with ⌘V)")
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
    }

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

    static func label(_ mode: String) -> String {
        switch mode {
        case "acceptEdits": "Accept edits"
        case "plan": "Plan mode"
        case "auto": "Auto mode"
        case "bypassPermissions": "Bypass permissions"
        case "dontAsk": "Don’t ask"
        default: "Ask before edits"
        }
    }

    static func color(_ mode: String) -> Color {
        switch mode {
        case "acceptEdits": Color(hex: 0xA596F2)
        case "plan": Color(hex: 0x78B8B4)
        case "auto": Theme.accent
        case "bypassPermissions": Theme.error
        default: Theme.secondary
        }
    }

    var body: some View {
        Menu {
            ForEach(modes, id: \.self) { mode in
                Button {
                    conversation.setPermissionMode(mode)
                } label: {
                    if mode == conversation.permissionMode { Label(Self.label(mode), systemImage: "checkmark") } else { Text(Self.label(mode)) }
                }
            }
        } label: {
            Text(Self.label(conversation.permissionMode)).font(.system(size: 12))
                .foregroundStyle(Self.color(conversation.permissionMode))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .padding(.horizontal, 6)
        .help("Permission mode (⇧⇥)")
    }

    private var modes: [String] {
        ["default", "acceptEdits", "plan"] + (conversation.autoModeAvailable ? ["auto"] : []) + ["bypassPermissions"]
    }
}

/// The model menu, from Claude Code's own list (what /model offers).
private struct ModelMenu: View {
    @ObservedObject var conversation: Conversation

    var body: some View {
        Menu {
            if conversation.models.isEmpty { Text("Models appear after the first prompt") }
            ForEach(conversation.models, id: \.value) { m in
                Button {
                    conversation.setModel(m.value)
                } label: {
                    if m.value == conversation.model || m.value == conversation.pickedModel {
                        Label(m.name, systemImage: "checkmark")
                    } else {
                        Text(m.name)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(conversation.modelName ?? "Model")
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
            }
            .font(.system(size: 12))
            .foregroundStyle(Theme.secondary)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .padding(.horizontal, 8)
        .frame(height: 28)
    }
}

/// The composer's frame: a rounded field-coloured box in the column, or a
/// docked band across the window (full width).
private struct ComposerChrome: ViewModifier {
    let docked: Bool
    let dropping: Bool

    func body(content: Content) -> some View {
        if docked {
            content
                // ❯ in line with the sent prompts' ❯ above it (20 margin + 12).
                .padding(.top, 14).padding(.bottom, 12).padding(.leading, 32).padding(.trailing, 20)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.field.opacity(0.55))
                .overlay { if dropping { Rectangle().strokeBorder(Theme.accent, lineWidth: 1) } }
        } else {
            content
                .padding(.top, 12).padding(.bottom, 8).padding(.leading, 14).padding(.trailing, 10)
                .background(Theme.field, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(dropping ? Theme.accent : Theme.hairline, lineWidth: dropping ? 1 : 0.5))
        }
    }
}
