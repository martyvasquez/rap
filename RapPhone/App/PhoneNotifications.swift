import CloudKit
import RapLinkDiscovery
import UIKit
import UserNotifications

/// Notifications (docs/IPHONE-MILESTONE-1.md, step G). When a conversation on the Mac waits on
/// its person and this phone isn't connected, the Mac makes a record in iCloud; iCloud pushes
/// "<Mac> needs you" to every device subscribed to those records (PhoneModel's subscription).
/// From the notification: Approve and Deny send the choices the Mac named for them, and a tap
/// opens the app at that conversation.
final class PhoneNotifications: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        // Which choices these send is the Mac's to say (allow once, refuse once), never a
        // position in the list: agents order their choices differently.
        let approve = UNNotificationAction(identifier: AttentionNotice.approve, title: "Approve", options: [.authenticationRequired])
        let deny = UNNotificationAction(identifier: AttentionNotice.deny, title: "Deny", options: [.authenticationRequired, .destructive])
        center.setNotificationCategories([UNNotificationCategory(identifier: AttentionNotice.category, actions: [approve, deny],
                                                                 intentIdentifiers: [])])
#if DEBUG
        if SampleMac.wanted { return true }
#endif
        // Registering needs no permission and asks nothing; the question about showing
        // notifications is put later, once the Macs have been looked for (PhoneModel), so
        // that finding and joining a Mac never waits behind a prompt.
        application.registerForRemoteNotifications()
        // Started here and not by the first screen, which isn't drawn until the system's own
        // prompts are answered. Not for a launch in the background (a notification's button):
        // the link is loaded there only as far as the answer needs.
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
            switch action {
            case AttentionNotice.approve: await PhoneModel.shared.answer(record: record, session: session, approve: true)
            case AttentionNotice.deny: await PhoneModel.shared.answer(record: record, session: session, approve: false)
            case UNNotificationDefaultActionIdentifier: await PhoneModel.shared.open(record: record, session: session)
            default: break
            }
        }
    }
}
