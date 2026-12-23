import CloudKit
import RapLinkDiscovery
import UIKit
import UserNotifications

/// Notifications (docs/IPHONE-MILESTONE-1.md, step G). When a conversation on the Mac waits on
/// its person and this phone isn't connected, the Mac makes a record in iCloud; iCloud pushes
/// "<Mac> needs you" to every device subscribed to those records (PhoneModel's subscription).
/// A tap opens the app at that conversation and its request's card; nothing is answered
/// from the notification itself.
final class PhoneNotifications: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        // No buttons: "You always need to see what is asked of you" (the owner, 2026-12-23).
        // A subscription's category is fixed, so buttons showed on every notification, a
        // question's and a plan's included, where they could answer nothing. Registered with
        // none, which also replaces the two an earlier build registered.
        center.setNotificationCategories([UNNotificationCategory(identifier: AttentionNotice.category, actions: [], intentIdentifiers: [])])
#if DEBUG
        if SampleMac.wanted { return true }
#endif
        // Registering needs no permission and asks nothing; the question about showing
        // notifications is put later, once the Macs have been looked for (PhoneModel), so
        // that finding and joining a Mac never waits behind a prompt.
        application.registerForRemoteNotifications()
        // Started here and not by the first screen, which isn't drawn until the system's own
        // prompts are answered. Not for a launch in the background: there is nobody to show.
        if application.applicationState != .background { PhoneModel.shared.load() }
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        PhoneModel.shared.notifications.registered = true
        PhoneModel.shared.notifications.registrationProblem = nil
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) {
        PhoneModel.shared.notifications.registered = false
        PhoneModel.shared.notifications.registrationProblem = "This iPhone couldn't register for notifications: \(error.localizedDescription)"
    }

    /// A silent push, with the app in the background: an attention record was deleted (its
    /// request was answered on the Mac, or withdrawn), so its notification is taken down.
    /// Best-effort, as silent pushes are (delayed in Low Power Mode, not delivered to an app
    /// swiped away): coming back to the app still clears what's stale.
    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        guard let pushed = CKNotification(fromRemoteNotificationDictionary: userInfo) as? CKQueryNotification,
              pushed.queryNotificationReason == .recordDeleted, let record = pushed.recordID?.recordName else { return .noData }
        return await PhoneModel.shared.withdrawn(record: record) ? .newData : .noData
    }

    /// While the app is open. The Mac holds a notification back from a phone that's connected,
    /// so one that arrives here is for a Mac this phone can't reach just now: show it.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound, .list])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        // Plain values out here: the notification's objects can't cross to the main actor.
        let info = response.notification.request.content.userInfo
        let pushed = CKNotification(fromRemoteNotificationDictionary: info) as? CKQueryNotification
        let record = (info[AttentionNotice.recordKey] as? String) ?? pushed?.recordID?.recordName
        // Which conversation, when the Mac's record says it in the open (rap-link 0.3.3).
        let session = (info[AttentionNotice.sessionKey] as? String)
            ?? pushed?.recordFields?[CloudKitRegistryStore.attentionSessionKey] as? String
        let action = response.actionIdentifier
        nonisolated(unsafe) let done = completionHandler
        Task { @MainActor in
            defer { done() }
            guard let record else { return }
            if action == UNNotificationDefaultActionIdentifier { await PhoneModel.shared.open(record: record, session: session) }
        }
    }
}
