import Foundation

/// Whether the terminal cursor blinks. On by default; no settings window yet:
/// `defaults write com.martyvasquez.rap RapTerminalCursorBlink -bool false`.
final class TerminalCursorSetting {
    static let shared = TerminalCursorSetting()
    static let changed = Notification.Name("RapTerminalCursorChanged")
    private static let key = "RapTerminalCursorBlink"

    var blink: Bool {
        UserDefaults.standard.object(forKey: Self.key) as? Bool ?? true
    }
}
