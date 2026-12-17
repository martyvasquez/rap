import AppKit
import SwiftUI

/// Rap ▸ Settings… (⌘,). One page for now: Notifications, each kind's sound.
final class SettingsWindow: NSObject, NSWindowDelegate {
    static let shared = SettingsWindow()
    private var window: NSWindow?

    @objc func show(_ sender: Any?) {
        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 360),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Settings"
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: NotificationSettings())
        window.delegate = self
        window.center()
        window.setFrameAutosaveName("RapSettings")
        self.window = window
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) { window = nil }

    /// Back from fixing an agent in a terminal: check again.
    func windowDidBecomeKey(_ notification: Notification) { AgentStatus.shared.refresh(fresh: true) }
}

struct NotificationSettings: View {
    @AppStorage(Sounds.volumeKey) private var volume = Sounds.defaultVolume
    @AppStorage(SystemNotifications.enabledKey) private var terminalNotifications = true

    var body: some View {
        Form {
            AgentsSection()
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
        .formStyle(.grouped)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Settings ▸ Agents: each provider's state, a switch to use it, and the
/// one new conversations start with (docs/PROVIDERS.md ▸ 2c).
private struct AgentsSection: View {
    @ObservedObject var status = AgentStatus.shared

    var body: some View {
        Section {
            ForEach(Providers.all, id: \.id) { p in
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
            Picker("New conversations use", selection: Binding(get: { status.defaultProvider.id },
                                                              set: { id in Providers.provider(id: id).map(status.setDefault) })) {
                ForEach(Providers.all.filter { status.usable($0) }, id: \.id) { Text($0.productName).tag($0.id) }
            }
        } header: {
            Text("Agents")
        } footer: {
            Text("Rap needs one of these. Each new tab offers the ones that are on; ⏎ starts the one chosen here.")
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
