import AppKit
import UserNotifications

/// macOS notifications that programs in Rap's terminals ask for (OSC 9,
/// OSC 777), as Rex's "Terminal notifications" setting does. Shown when the
/// terminal isn't in front of you; clicking one goes to it. The text is the
/// program's, so it's cleaned (UntrustedText) and the title says which
/// terminal and project it came from. On by default; a switch in Settings.
final class SystemNotifications: NSObject, UNUserNotificationCenterDelegate {
    static let shared = SystemNotifications()
    static let enabledKey = "TerminalNotifications"

    static var enabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    /// The last one from each pane: a program can't flood the screen.
    private var lastShown: [UUID: Date] = [:]
    private var authorized: Bool?
    private var center: UNUserNotificationCenter { UNUserNotificationCenter.current() }

    /// Becomes the delegate, for clicks (at launch).
    func start() { center.delegate = self }

    func terminalAsked(title: String, body: String, pane: Pane, project: Project) {
        guard Self.enabled, !ActivityCenter.shared.isFocused(pane.id) else { return }
        if let last = lastShown[pane.id], Date().timeIntervalSince(last) < 2 { return }
        lastShown[pane.id] = Date()
        let text = UntrustedText.clean(body, max: 400)
        let heading = UntrustedText.clean(title)
        guard !text.isEmpty || !heading.isEmpty else { return }
        let content = UNMutableNotificationContent()
        // Which terminal it came from, so a program can't pass for another.
        content.title = "\(pane.terminalName) · \(project.name)"
        content.subtitle = heading
        content.body = text
        content.userInfo = ["pane": pane.id.uuidString]
        content.threadIdentifier = pane.id.uuidString
        post(content)
    }

    /// Asks for permission the first time one would be shown.
    private func post(_ content: UNMutableNotificationContent) {
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        Task {
            if authorized == nil {
                authorized = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
            }
            guard authorized == true else { return }
            try? await center.add(request)
        }
    }

    // MARK: Delegate

    /// Shown even while Rap is in front (it's another pane that asked).
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let id = (response.notification.request.content.userInfo["pane"] as? String).flatMap(UUID.init(uuidString:)) else { return }
        await MainActor.run { AppDelegate.shared.go(toPane: id) }
    }
}
