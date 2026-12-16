import Foundation

/// Whether the terminal cursor blinks. On by default; no settings window yet:
/// `defaults write com.martyvasquez.claudia ClaudiaTerminalCursorBlink -bool false`.
final class TerminalCursorSetting {
    static let shared = TerminalCursorSetting()
    static let changed = Notification.Name("ClaudiaTerminalCursorChanged")
    private static let key = "ClaudiaTerminalCursorBlink"

    var blink: Bool {
        UserDefaults.standard.object(forKey: Self.key) as? Bool ?? true
    }
}
