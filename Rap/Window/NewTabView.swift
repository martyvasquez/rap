import AppKit
import SwiftUI

/// An empty new tab: where you choose what it becomes. ⏎ starts a
/// conversation with the default agent; each agent turned on in Settings
/// has its own row and key (c Claude, x Codex); t opens a terminal.
struct NewTabView: View {
    let projectName: String
    /// In a split: "New pane in…".
    var isPane = false
    let openConversation: (Provider) -> Void
    let openTerminal: () -> Void
    @ObservedObject var status = AgentStatus.shared

    /// Each provider's key on this screen.
    static func key(_ p: Provider) -> String { p.id == "codex" ? "x" : String(p.id.prefix(1)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("New \(isPane ? "pane" : "tab") in \(projectName)").foregroundStyle(Theme.faint)
            VStack(alignment: .leading, spacing: 4) {
                let offered = status.offered
                ForEach(Array(offered.enumerated()), id: \.element.id) { i, p in
                    choice(mark: "❯", title: offered.count > 1 ? "Start a conversation with \(p.agentName)" : "Start a conversation",
                           note: i == 0 ? "⏎" : Self.key(p), enabled: true) { openConversation(p) }
                }
                choice(mark: ">_", title: "Open a terminal", note: "t", enabled: true, action: openTerminal)
            }
        }
        .font(Theme.content)
        .frame(maxWidth: 460, alignment: .leading)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.page)
    }

    private func choice(mark: String, title: String, note: String, enabled: Bool,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Text(mark).foregroundStyle(enabled ? Theme.accent : Theme.faint).frame(width: 18, alignment: .leading)
                Text(title).foregroundStyle(enabled ? Color.white : Theme.faint)
                Spacer()
                Text(note).font(Theme.codeSmall).foregroundStyle(Theme.faint)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(enabled ? Color.white.opacity(0.05) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

/// Hosts a new tab and takes its keys itself: ⏎ or c starts a
/// conversation, t opens a terminal. As the window's first responder it gets
/// them the moment the tab shows (SwiftUI's own key handling needs focus
/// inside the view first, which only a click gave it).
final class NewTabHostingView: NSHostingView<NewTabView> {
    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .option, .control])
        guard mods.isEmpty else { return super.keyDown(with: event) }
        let status = AgentStatus.shared
        switch event.keyCode {
        case 36, 76: rootView.openConversation(status.defaultProvider)   // Return, Enter
        default:
            let key = event.charactersIgnoringModifiers?.lowercased()
            if key == "t" { rootView.openTerminal(); return }
            if let p = status.offered.first(where: { NewTabView.key($0) == key }) { rootView.openConversation(p); return }
            super.keyDown(with: event)
        }
    }
}

/// No projects yet.
struct WelcomeView: View {
    let newProject: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("No projects yet.").foregroundStyle(Theme.faint)
            Button(action: newProject) {
                HStack(spacing: 10) {
                    Text("❯").foregroundStyle(Theme.accent)
                    Text("Add a project folder…").foregroundStyle(Color.white)
                    Spacer()
                    Text("⇧⌘N").font(Theme.codeSmall).foregroundStyle(Theme.faint)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .font(Theme.content)
        .frame(maxWidth: 460, alignment: .leading)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.page)
    }
}
