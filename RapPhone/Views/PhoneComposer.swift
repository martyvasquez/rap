import RapSessionContract
import SwiftUI

/// Under the transcript: a prompt to send to the Mac, a stop for the running turn, and the
/// mode and the model, as the Mac's composer has them. What's typed is the Mac's turn: it
/// shows in the transcript when the Mac says it was posted, and waits in the Mac's queue if a
/// turn is running.
struct PhoneComposer: View {
    let conversation: PhoneConversation
    /// The Mac can't be reached now, in words; nil when it can.
    let trouble: String?
    @State private var text = PhoneComposer.firstDraft
    @State private var sending = false
    @FocusState private var focused: Bool

    private var typed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var usable: Bool { trouble == nil && conversation.following == .following }
    private var agent: String { conversation.summary?.agentName ?? "the agent" }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let refusal = conversation.refusal {
                Text(refusal).font(PhoneTheme.contentSmall).foregroundStyle(PhoneTheme.error)
            }
            HStack(alignment: .bottom, spacing: 8) {
                HStack(alignment: .top, spacing: 8) {
                    Text("❯").foregroundStyle(usable ? PhoneTheme.accent : PhoneTheme.faint)
                    TextField("", text: $text, axis: .vertical)
                        .lineLimit(1...6)
                        .foregroundStyle(.white)
                        .tint(PhoneTheme.accent)
                        .focused($focused)
                        .disabled(!usable)
                        // Drawn here, not as the field's own prompt, which sat a line low.
                        .overlay(alignment: .topLeading) {
                            if text.isEmpty {
                                Text(placeholder).foregroundStyle(PhoneTheme.faint).lineLimit(1).allowsHitTesting(false)
                            }
                        }
                }
                .font(PhoneTheme.content)
                .padding(.horizontal, 12).padding(.vertical, 10)
                .background(PhoneTheme.field, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.white.opacity(0.10)))

                if conversation.phase == .working, typed.isEmpty {
                    button("stop.fill", "Stop", PhoneTheme.attention) { Task { await conversation.interrupt() } }
                        .disabled(!usable)
                } else {
                    button("arrow.up", conversation.phase == .working ? "Send When It's Done" : "Send", PhoneTheme.accent) { send() }
                        .disabled(!usable || typed.isEmpty || sending)
                }
            }
            HStack(spacing: 14) {
                if !conversation.modes.isEmpty {
                    Menu {
                        Picker("Mode", selection: mode) {
                            ForEach(conversation.modes, id: \.id) { Text($0.name).tag($0.id) }
                        }
                    } label: { hint(modeName, "chevron.up.chevron.down") }
                }
                Spacer(minLength: 0)
                if !conversation.models.isEmpty {
                    Menu {
                        Picker("Model", selection: model) {
                            ForEach(conversation.models, id: \.value) { Text($0.name).tag($0.value) }
                        }
                    } label: { hint(modelName, "chevron.up.chevron.down") }
                } else if let name = conversation.model {
                    Text(name).font(PhoneTheme.contentSmall).foregroundStyle(PhoneTheme.faint)
                }
            }
            .disabled(!usable)
        }
        .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 8)
        .background(PhoneTheme.page)
#if DEBUG
        // (To see a prompt sent with nobody to tap: `-RapDraft "…" -RapSendDraft YES`.)
        .task {
            guard UserDefaults.standard.bool(forKey: "RapSendDraft") else { return }
            try? await Task.sleep(for: .seconds(3))
            send()
        }
#endif
    }

    private var placeholder: String {
        if let trouble { return trouble }
        switch conversation.following {
        case .gone: return "Closed on your Mac"
        case .opening, .failed: return "Opening…"
        case .following: return conversation.phase == .working ? "Queue a message for \(agent)" : "Ask \(agent) to make changes"
        }
    }

    private func send() {
        let prompt = typed
        guard !prompt.isEmpty, !sending else { return }
        sending = true
        Task {
            // Kept if the Mac didn't take it, to send again.
            if await conversation.send(prompt), typed == prompt { text = "" }
            sending = false
        }
    }

    // What's shown is what the Mac says is in force; a choice is asked of the Mac.
    private var mode: Binding<String> {
        Binding(get: { conversation.mode }, set: { new in Task { await conversation.setMode(new) } })
    }
    private var model: Binding<String> {
        Binding(get: { conversation.model ?? "" }, set: { new in Task { await conversation.setModel(new) } })
    }
    private var modeName: String { conversation.modes.first { $0.id == conversation.mode }?.name ?? conversation.mode }
    private var modelName: String {
        // The Mac's own words when it sends them: "Default · High" before the agent starts.
        if let label = conversation.modelLabel { return label }
        guard let id = conversation.model else { return "Default" }
        return conversation.models.first { $0.value == id }?.name ?? id
    }

    private func hint(_ words: String, _ symbol: String) -> some View {
        HStack(spacing: 4) {
            Text(words).lineLimit(1)
            Image(systemName: symbol).font(.system(size: 9))
        }
        .font(PhoneTheme.contentSmall).foregroundStyle(PhoneTheme.secondary)
        .contentShape(Rectangle())
    }

    private func button(_ symbol: String, _ label: String, _ color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) { RoundSymbol(symbol: symbol, color: color) }
            .accessibilityLabel(label)
    }

    /// A round button's face, greyed when there's nothing for it to do.
    private struct RoundSymbol: View {
        let symbol: String
        let color: Color
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            Image(systemName: symbol).font(.system(size: 15, weight: .semibold))
                .foregroundStyle(enabled ? .white : PhoneTheme.faint)
                .frame(width: 40, height: 40)
                .background(enabled ? color : PhoneTheme.field, in: Circle())
        }
    }

    /// (Debug builds: a draft to look at the composer with, `-RapDraft "…"`.)
    private static var firstDraft: String {
#if DEBUG
        UserDefaults.standard.string(forKey: "RapDraft") ?? ""
#else
        ""
#endif
    }
}
