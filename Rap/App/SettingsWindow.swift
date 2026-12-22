import AppKit
import SwiftUI

/// Rap ▸ Settings… (⌘,): a tabbed window, the tabs in its toolbar as in
/// the system's own settings windows: Agents, Conversations, Notifications
/// (and, in Rap Debug for now, Devices: docs/LINK.md).
/// The window takes each tab's height.
final class SettingsWindow: NSObject, NSWindowDelegate {
    static let shared = SettingsWindow()
    private var window: NSWindow?
    private var tabs: NSTabViewController?

    enum Tab: Int { case agents, conversations, notifications }

    @objc func show(_ sender: Any?) { open(nil) }

    /// Rap ▸ Check Agent Setup…: the Agents tab, checked afresh.
    @objc func showAgents(_ sender: Any?) {
        open(.agents)
        AgentStatus.shared.refresh(fresh: true)
    }

    func open(_ tab: Tab?) {
        if let window {
            if let tab { tabs?.selectedTabViewItemIndex = tab.rawValue }
            window.makeKeyAndOrderFront(nil)
            return
        }
        let controller = NSTabViewController()
        controller.tabStyle = .toolbar
        controller.transitionOptions = [.allowUserInteraction]
        var pages = [
            ("Agents", "cpu", AnyView(AgentsPane())),
            ("Conversations", "bubble.left.and.text.bubble.right", AnyView(ConversationsPane())),
            ("Notifications", "bell.badge", AnyView(NotificationsPane())),
        ]
        #if DEBUG
        pages.append(("Devices", "macbook.and.iphone", AnyView(DevicesPane())))
        #endif
        for (title, symbol, view) in pages {
            let host = NSHostingController(rootView: view.environment(\.colorScheme, .dark))
            host.sizingOptions = [.preferredContentSize]
            host.title = title   // the window's title while the tab shows
            let item = NSTabViewItem(viewController: host)
            item.label = title
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            controller.addTabViewItem(item)
        }
        let window = NSWindow(contentViewController: controller)
        window.styleMask = [.titled, .closable]
        window.toolbarStyle = .preference
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.delegate = self
        if let tab { controller.selectedTabViewItemIndex = tab.rawValue }
        window.center()
        window.setFrameAutosaveName("RapSettings")
        tabs = controller
        self.window = window
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
        tabs = nil
    }

    /// Back from fixing an agent in a terminal: check again.
    func windowDidBecomeKey(_ notification: Notification) { AgentStatus.shared.refresh(fresh: true) }
}

/// One tab: a grouped form at the window's width, as tall as it needs.
struct SettingsPane<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        Form { content }
            .formStyle(.grouped)
            .frame(width: 540)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Agents: each agent's state, switch and fix, and its default permissions.
private struct AgentsPane: View {
    var body: some View { SettingsPane { AgentsSection() } }
}

/// Conversations: what new ones start with.
private struct ConversationsPane: View {
    @ObservedObject var status = AgentStatus.shared
    var body: some View {
        SettingsPane {
            Section {
                NewConversationRows(status: status)
            } footer: {
                Text("In a conversation, the model button chooses the agent, model and reasoning; the one chosen there is what “the last one chosen” means.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

/// Notifications: each kind's sound, the volume, and terminal notifications.
private struct NotificationsPane: View {
    @AppStorage(Sounds.volumeKey) private var volume = Sounds.defaultVolume
    @AppStorage(SystemNotifications.enabledKey) private var terminalNotifications = true

    var body: some View {
        SettingsPane {
            Section {
                ForEach(NotificationList.order, id: \.self) { SoundRow(kind: $0) }
            } header: {
                Text("Sounds")
            } footer: {
                Text("Played when a conversation you aren't looking at finishes, fails or needs you, or a program in a terminal says so (Claude Code and Codex do). It also shows in the notifications dropdown (the eye in the title bar) until you go to it.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                HStack(spacing: 10) {
                    Text("Volume")
                    Spacer()
                    Image(systemName: "speaker.fill").foregroundStyle(.secondary)
                    Slider(value: $volume, in: 0...1).frame(width: 180)
                    Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
                }
            }
            Section {
                Toggle(isOn: $terminalNotifications) {
                    Text("Terminal notifications")
                    Text("Let programs send macOS notifications with OSC 9 or OSC 777.")
                }
            }
        }
    }
}

/// Settings ▸ Agents: each provider's state, a switch to use it, and the
/// one new conversations start with (docs/PROVIDERS.md ▸ 2c).
private struct AgentsSection: View {
    @ObservedObject var status = AgentStatus.shared

    var body: some View {
        Section {
            // Each list keyed apart: the same agent ids in two lists of one
            // section are taken for the same rows (the second drew twice and
            // hid the first, 2026-12-17).
            ForEach(Providers.all.map { ("status-" + $0.id, $0) }, id: \.0) { _, p in
                let state = status.state(p)
                HStack {
                    Toggle(isOn: Binding(get: { AgentStatus.isEnabled(p) }, set: { status.setEnabled(p, $0) })) {
                        Text(p.productName)
                        HStack(spacing: 5) {
                            Circle().fill(state.isReady ? Color.green : state == .checking ? Color.gray : Color.orange)
                                .frame(width: 6, height: 6)
                            Text(state.words)
                        }
                        .font(.caption).foregroundStyle(.secondary)
                    }
                    if let fix = fix(p, state) {
                        Button(fix.title, action: fix.run).controlSize(.small)
                    }
                }
            }
            ForEach(Providers.all.filter { status.usable($0) && $0.canSetDefaultMode }.map { ("mode-" + $0.id, $0) }, id: \.0) { _, p in
                DefaultModeRow(provider: p)
            }
        } footer: {
            Text("Rap needs one of these. A default permission chosen here is written to the agent's own settings (a backup is kept beside the file), so it holds in every project, in Rap and in a terminal, unless a project overrides it.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .onAppear { status.refresh() }
    }

    /// What would make it ready: install, update or sign in, in a Rap
    /// terminal (or the install page); checked again afterwards.
    private func fix(_ p: Provider, _ state: AgentStatus.State) -> (title: String, run: () -> Void)? {
        let c = p.check
        func terminal(_ command: String) -> () -> Void {
            { AppDelegate.shared.runInTerminal(command) }
        }
        switch state {
        case .missing, .tooOld:
            let verb = state == .missing ? "Install" : "Update"
            if let command = c.installCommand { return ("\(verb)…", terminal(command)) }
            if let page = c.installPage { return ("\(verb)…", { NSWorkspace.shared.open(page) }) }
            return nil
        case .signedOut:
            return c.signInCommand.map { ("Sign In…", terminal($0)) }
        default:
            return nil
        }
    }
}

/// An agent's default permission mode, chosen from a menu: it's written to
/// the agent's own user-level settings (every project, in Rap and in a
/// terminal), then read back so the menu shows what's really in force. The
/// built-in default removes the setting. A project overriding it is noted;
/// Open… shows the file.
private struct DefaultModeRow: View {
    let provider: Provider
    @State private var current: DefaultMode?
    @State private var problem: String?

    /// The agent's mode when nothing is set.
    private var builtIn: String { provider.id == "claude" ? "default" : "auto" }

    var body: some View {
        let project = AppDelegate.shared.frontProject
        let here = project.flatMap { provider.defaultMode(cwd: $0.path) }
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Picker(selection: Binding(get: { current?.file == nil ? "" : current?.mode ?? "" }, set: choose)) {
                    Text("Built-in default (\(name(builtIn)))").tag("")
                    Divider()
                    ForEach(provider.defaultModeChoices, id: \.id) { Text($0.name).tag($0.id) }
                    // A mode set in the file that isn't in the menu still shows.
                    if let c = current, c.file != nil, !provider.defaultModeChoices.contains(where: { $0.id == c.mode }) {
                        Text(name(c.mode)).tag(c.mode)
                    }
                } label: {
                    Text("\(provider.productName) default permissions")
                    Text(source).font(.caption).foregroundStyle(.secondary)
                }
                Button("Open…") { open(current?.file ?? editableFile) }.controlSize(.small)
            }
            if let here, here.fromProject, let project {
                Text("In \(project.name): \(name(here.mode)), from its own \((here.file.map { ($0 as NSString).lastPathComponent }) ?? "settings") (this project overrides it)")
                    .font(.caption).foregroundStyle(.orange)
            }
            if let problem { Text(problem).font(.caption).foregroundStyle(.red) }
        }
        .onAppear { current = provider.defaultMode(cwd: nil) }
    }

    private func name(_ mode: String) -> String { provider.modes.first { $0.id == mode }?.name ?? mode }

    private var source: String {
        guard let file = current?.file else { return "Not set: \(provider.productName)’s built-in default · every project" }
        return "From \((file as NSString).abbreviatingWithTildeInPath) · every project, in Rap and in a terminal"
    }

    private var editableFile: String {
        provider.id == "codex" ? CodexProvider.configFile : ClaudeProvider.userSettingsFile
    }

    /// Writes it, after asking for the modes that never ask.
    private func choose(_ id: String) {
        let mode = id.isEmpty ? nil : id
        if let mode, ["bypassPermissions", "full-access"].contains(mode) {
            let alert = NSAlert()
            alert.messageText = "Make \(name(mode)) the default for every project?"
            alert.informativeText = "\(provider.productName) will run commands and change files without asking, in every project, in Rap and in a terminal."
            alert.addButton(withTitle: "Make It the Default")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        do {
            try provider.setDefaultMode(mode)
            let now = provider.defaultMode(cwd: nil)
            current = now
            // Read back: say so if what's in force isn't what was chosen.
            problem = now?.mode == (mode ?? builtIn) ? nil : "The setting didn’t take: \(provider.productName) reads “\(now.map { name($0.mode) } ?? "?")”."
        } catch {
            problem = error.localizedDescription
        }
    }

    /// Opens it in the app for its type (a text editor), creating an empty one if needed.
    private func open(_ file: String) {
        if !FileManager.default.fileExists(atPath: file) {
            try? FileManager.default.createDirectory(atPath: (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: file, contents: Data(file.hasSuffix(".json") ? "{}\n".utf8 : "".utf8))
        }
        let url = URL(fileURLWithPath: file)
        if !NSWorkspace.shared.open(url) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }
}

/// "New conversations start with": the last one chosen in the picker, each
/// agent's own default (with which agent), or a pinned agent, model and
/// reasoning.
private struct NewConversationRows: View {
    @ObservedObject var status: AgentStatus
    @State private var start = NewConversationDefaults.start
    @State private var pinned = NewConversationDefaults.pinned

    private var agents: [Provider] { Providers.all.filter { status.usable($0) } }

    var body: some View {
        Picker("New conversations start with", selection: $start) {
            Text("The last one chosen").tag(NewConversationDefaults.Start.last)
            Text("An agent’s own default").tag(NewConversationDefaults.Start.agentDefault)
            Text("A model I choose").tag(NewConversationDefaults.Start.pinned)
        }
        .onChange(of: start) { _, v in
            NewConversationDefaults.start = v
            if v == .pinned, pinned == nil { pin(status.defaultProvider.id, model: nil, effort: nil) }
        }
        switch start {
        case .last:
            LabeledContent("Last chosen", value: lastWords)
        case .agentDefault:
            Picker("Agent", selection: Binding(get: { status.defaultProvider.id },
                                               set: { id in Providers.provider(id: id).map(status.setDefault) })) {
                ForEach(agents, id: \.id) { Text($0.productName).tag($0.id) }
            }
        case .pinned:
            let agentID = pinned?.providerID ?? status.defaultProvider.id
            let models = ModelCatalog.models(agentID)
            Picker("Agent", selection: Binding(get: { agentID }, set: { pin($0, model: nil, effort: nil) })) {
                ForEach(agents, id: \.id) { Text($0.productName).tag($0.id) }
            }
            Picker("Model", selection: Binding(get: { pinned?.model ?? "" }, set: { pin(agentID, model: $0.isEmpty ? nil : $0, effort: nil) })) {
                Text("Its default").tag("")
                ForEach(models, id: \.value) { Text($0.name).tag($0.value) }
            }
            let efforts = models.first { $0.value == pinned?.model }?.efforts ?? []
            if !efforts.isEmpty {
                Picker("Reasoning", selection: Binding(get: { pinned?.effort ?? "" },
                                                       set: { pin(agentID, model: pinned?.model, effort: $0.isEmpty ? nil : $0) })) {
                    Text("The model’s default").tag("")
                    ForEach(efforts, id: \.self) { Text(ModelPicker.effortLabel($0)).tag($0) }
                }
            }
        }
    }

    private func pin(_ agent: String, model: String?, effort: String?) {
        pinned = .init(providerID: agent, model: model, effort: effort)
        NewConversationDefaults.pinned = pinned
    }

    private var lastWords: String {
        guard let l = NewConversationDefaults.last, let p = Providers.provider(id: l.providerID) else {
            return "None yet (each agent’s default until you choose one)"
        }
        let model = ModelCatalog.models(p.id).first { $0.value == l.model }?.name ?? l.model ?? "its default model"
        return [p.productName, model, l.effort.map(ModelPicker.effortLabel)].compactMap { $0 }.joined(separator: " · ")
    }
}

private struct SoundRow: View {
    let kind: Conversation.Alert
    @AppStorage private var name: String

    init(kind: Conversation.Alert) {
        self.kind = kind
        _name = AppStorage(wrappedValue: Sounds.defaults[kind] ?? Sounds.none, Sounds.key(for: kind))
    }

    var body: some View {
        HStack(spacing: 10) {
            KindBadge(kind: kind, size: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(kind.title)
                Text(kind.explanation).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Picker("", selection: $name) {
                Text(Sounds.none).tag(Sounds.none)
                Divider()
                ForEach(Sounds.available, id: \.self) { Text($0).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            .onChange(of: name) { _, new in Sounds.play(named: new) }
            Button { Sounds.play(named: name) } label: {
                Image(systemName: "play.fill")
            }
            .buttonStyle(.borderless)
            .disabled(name == Sounds.none)
            .help("Play")
        }
    }
}

extension Conversation.Alert {
    var explanation: String {
        switch self {
        case .done: "An agent finished a turn."
        case .error: "A turn ended with an error, or the agent stopped."
        case .attention: "An agent asks for permission or a choice."
        }
    }
}
