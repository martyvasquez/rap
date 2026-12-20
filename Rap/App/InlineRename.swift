import AppKit
import SwiftUI

/// Renaming in place: hold a name for half a second (without moving) and
/// it becomes this field, its text selected. Return or clicking elsewhere
/// saves; Esc cancels. Used for projects, groups, tabs and pane headers.
struct RenameField: View {
    @Binding var editing: Bool
    let initial: String
    var font: Font = Theme.control
    /// Grey text while it's empty.
    var prompt: String = ""
    /// Losing focus keeps the text (renaming); false: it cancels (naming
    /// something new, where clicking away shouldn't make it).
    var saveOnBlur = true
    let commit: (String) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $text, prompt: Text(prompt).foregroundStyle(Theme.faint))
            .textFieldStyle(.plain)
            .font(font)
            .foregroundStyle(Theme.text)
            .focused($focused)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(Theme.field, in: RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.accent.opacity(0.7), lineWidth: 1))
            .onAppear {
                text = initial
                // After the field is in the window; focusing selects the text.
                DispatchQueue.main.async { focused = true }
            }
            .onSubmit { finish(save: true) }
            .onExitCommand { finish(save: false) }
            .onChange(of: focused) { _, now in if !now { finish(save: saveOnBlur) } }
    }

    private func finish(save: Bool) {
        guard editing else { return }
        editing = false
        if save, text != initial { commit(text) }
    }
}

extension View {
    /// Starts renaming when the view is held for half a second. On a view
    /// that's also a button, `consumed` is set so the click that ends the
    /// hold doesn't also act.
    func holdToRename(_ start: @escaping () -> Void) -> some View {
        simultaneousGesture(
            LongPressGesture(minimumDuration: 0.5, maximumDistance: 4).onEnded { _ in start() })
    }
}
