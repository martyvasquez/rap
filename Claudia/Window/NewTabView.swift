import SwiftUI

/// An empty new tab: where you choose what it becomes. ⏎ (or c) starts a
/// conversation, t opens a terminal.
struct NewTabView: View {
    let projectName: String
    let openConversation: () -> Void
    let openTerminal: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("New tab in \(projectName)").foregroundStyle(Theme.faint)
            VStack(alignment: .leading, spacing: 4) {
                choice(mark: "❯", title: "Start a conversation", note: "⏎", enabled: true, action: openConversation)
                choice(mark: ">_", title: "Open a terminal", note: "t", enabled: true, action: openTerminal)
            }
        }
        .font(Theme.content)
        .frame(maxWidth: 460, alignment: .leading)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.page)
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.return) { openConversation(); return .handled }
        .onKeyPress("c") { openConversation(); return .handled }
        .onKeyPress("t") { openTerminal(); return .handled }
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
