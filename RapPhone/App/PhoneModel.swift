import CloudKit
import Foundation
import Observation
import RapLinkClient
import RapLinkCore
import RapLinkDiscovery
import RapSessionContract
import UIKit
import UserNotifications

/// One of the owner's Macs as the phone shows it: the link's connection to it and the
/// conversations it lists.
@Observable final class PhoneMac: Identifiable {
    let id: String
    /// The link's own object for this Mac; nil for the sample Mac (SampleMac.swift).
    let host: LinkedHost?
    let sessions = MacSessions()
    private var sampleName = ""
    private var sampleState: HostConnection.State = .idle
    private var sampleLost = false

    init(host: LinkedHost) {
        id = host.id
        self.host = host
#if DEBUG
        sessions.trace = { PhoneLog.note("\(host.id.suffix(6)) \($0)") }
#endif
        // Every update from the Mac, after the link has applied it.
        host.onUpdate = { [weak self, weak host] update in
            self?.sessions.take(update, from: host?.connection)
#if DEBUG
            // How it got there (rap-link 0.6.0: `route=local` is the Mac's standing listener,
            // with no exchange through iCloud). The link writes it a moment after the state.
            if case .state(.connected) = update, let host {
                Task {
                    try? await Task.sleep(for: .milliseconds(200))
                    PhoneLog.note("\(host.id.suffix(6)) connect: \(host.lastAttempt ?? "-"); standing endpoints in the ticket: \(host.localEndpoints.count)")
                }
            }
#endif
        }
        // Already signed in before anyone listened: ask now.
        sessions.take(.state(host.state), from: host.connection)
        if host.state == .connected { sessions.take(.sessionsChanged, from: host.connection) }
    }

    init(sample name: String, connection: HostConnection) {
        id = "sample"
        host = nil
        sampleName = name
#if DEBUG
        sessions.trace = { PhoneLog.note("sample \($0)") }
#endif
        Task { [weak self] in
            for await update in connection.updates {
                guard let self else { return }
                if case .state(let s) = update { self.sampleState = s }
                self.sessions.take(update, from: connection)
            }
        }
        sampleState = .connected
        sessions.take(.sessionsChanged, from: connection)
#if DEBUG
        if SampleMac.lost {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(5))
                self?.sampleLost = true
            }
        }
#endif
    }

    var name: String { host?.displayName ?? sampleName }
    var state: HostConnection.State { host?.state ?? (sampleLost ? .waitingToReconnect(attempt: 1, seconds: 5) : sampleState) }

    /// False once the Mac has said which contracts it speaks and Rap's isn't one (another app
    /// of the owner's using the same link). Unknown until the first sign-in: shown meanwhile.
    var speaksRap: Bool { host?.contracts.map { $0.contains(SessionContract.id) } ?? true }

    /// False for a Mac on the account that has given this iPhone no ticket and isn't being
    /// tried: one that runs another app on the same link, or a Rap that hasn't approved this
    /// phone yet. There is nothing to connect to, so it isn't listed as connecting.
    var approved: Bool {
        guard let host else { return true }
        return host.hasTicket || host.state != .idle
    }

    /// For a conversation already on screen when the Mac can't be reached.
    var lost: String {
        switch state {
        case .revoked: "This Mac no longer trusts this iPhone."
        case .pendingApproval: "Waiting to be approved on the Mac."
        default: "Not connected to \(name). What's here may be out of date. Trying again…"
        }
    }

    /// Why this Mac's list may be out of date, in words; nil when signed in.
    var trouble: String? {
        switch state {
        case .connected: nil
        case .idle, .connecting, .authenticating: "Connecting…"
        case .pendingApproval: "Waiting to be approved on the Mac"
        case .waitingToReconnect: "Can't reach this Mac. Trying again…"
        case .revoked: "This Mac no longer trusts this iPhone"
        case .stopped: "Not connected"
        }
    }
}

/// The app's model: the link to the owner's Macs, and a `PhoneMac` for each.
@Observable final class PhoneModel {
    static let shared = PhoneModel()

    /// The iCloud container the Mac publishes itself in. It must be the Mac's own, in the same
    /// environment, or the two never meet (rap-link's docs/ICLOUD-SCHEMA.md).
    static let container = "iCloud.dev.maclink"

    /// Nil when the app shows the sample Mac instead of the owner's.
    private let link: LinkClient?
    /// The registry in iCloud, for the subscription that brings notifications.
    private let store: CloudKitRegistryStore?
    private(set) var macs: [PhoneMac] = []

    /// How notifications stand, for the line under the list when they can't arrive.
    struct Notifications {
        /// What the person answered when asked; nil until they have.
        var allowed: Bool?
        var registered: Bool?
        var registrationProblem: String?
        var subscribed = UserDefaults.standard.bool(forKey: AttentionNotice.subscribedKey)
        var problem: String?

        /// Why a notification can't arrive, in words; nil when nothing is known to be wrong.
        /// From how things stand now, never from what was true at launch.
        var trouble: String? {
            if allowed == false { return "Notifications are off for Rap: turn them on in Settings to hear when a conversation needs you." }
            if registered == false { return registrationProblem }
            return problem
        }
    }
    var notifications = Notifications()
    private var subscribing = false
    private var subscribingToWithdrawals = false
    private var asked = false
    /// Requests seen waiting, record → conversation, for a notification tapped afterwards.
    private var seen = UserDefaults.standard.dictionary(forKey: "attention.seen") as? [String: String] ?? [:]
    private var seenOrder = UserDefaults.standard.stringArray(forKey: "attention.seenOrder") ?? []
    /// Where a tapped notification leads, until the list has gone there.
    var opening: AttentionTarget?
    private var loaded = false

    /// The Macs to list: those that run Rap, or haven't said yet.
    var shown: [PhoneMac] { macs.filter { $0.speaksRap && $0.approved } }
    /// Macs on the account that have given this iPhone nothing to connect with.
    var unapproved: [PhoneMac] { macs.filter { $0.speaksRap && !$0.approved } }
    var account: AccountState? { link?.account }
    /// Looked in iCloud at least once.
    var looked: Bool { link == nil || link?.lastRefresh != nil || link?.refreshError != nil }
    var problem: String? { link?.setupError ?? link?.refreshError }

    init() {
#if DEBUG
        if SampleMac.wanted { link = nil; store = nil; return }
#endif
        // A copy of the registry on disk, so a launch reads only what changed (without it, the
        // zone's whole history: 7–9 s on a device).
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = CloudKitRegistryStore(containerID: Self.container, cacheURL: folder.appendingPathComponent("registry-cache.plist"))
        self.store = store
        let service = (Bundle.main.bundleIdentifier ?? "com.martyvasquez.rap") + ".link"
        // With the contract named, the link signs in only to Macs that speak it.
        link = LinkClient(configuration: .init(deviceName: UIDevice.current.name,
                                               platform: "iOS \(UIDevice.current.systemVersion)",
                                               keychainService: service, contract: SessionContract.id),
                          store: store)
    }

    func load() {
        guard !loaded else { return }
        loaded = true
#if DEBUG
        if link == nil {
            if SampleMac.long > 0 { PhoneLog.watchMainThread(for: 40) }
            Task { macs = [await SampleMac.start()] }
            return
        }
#endif
        guard let link else { return }
        link.onHostsChanged = { [weak self] in self?.sync() }
        link.onRefresh = { [weak self] in
            self?.sync()
            Task {
                await self?.askToNotify()
                await self?.subscribe()
                await self?.subscribeToWithdrawals()
            }
        }
        link.load()
        // The link looks once a minute. A first look that fails (no network yet, iCloud not
        // ready in an app just installed) shouldn't leave the phone unjoined that long.
        Task { [weak self] in
            for _ in 0..<12 {
                try? await Task.sleep(for: .seconds(5))
                guard let link = self?.link, link.lastRefresh == nil else { return }
                await link.refresh()
            }
        }
        NotificationCenter.default.addObserver(forName: .CKAccountChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                await self?.forgetSubscriptionsIfTheAccountIsAnother()
                await self?.link?.accountChanged()
                self?.sync()
            }
        }
    }

    /// One `PhoneMac` per Mac the link knows, in the link's order.
    private func sync() {
        guard let link else { return }
        macs = link.hosts.map { h in macs.first { $0.host === h } ?? PhoneMac(host: h) }
        // A Mac that has said it doesn't run Rap (another app of the owner's on the same
        // link) is hidden, and not worth a connection either: left alone, the link kept
        // trying it at every launch. Its app has its own key, so it won't turn into a Rap.
        for mac in macs where !mac.speaksRap && mac.host?.state != .idle && mac.host?.state != .stopped {
            mac.host?.disconnect()
        }
    }

    func cameToFront() {
#if DEBUG
        PhoneLog.note("front")
#endif
        load()
        link?.didEnterForeground()
        Task {
            await checkNotifications()
            await clearAnswered()
        }
    }
    func wentAway() {
#if DEBUG
        PhoneLog.note("away")
#endif
        link?.didEnterBackground()
    }

    /// Pulled down: read iCloud again and check every connection now.
    func refresh() async { await link?.checkAll() }

    // MARK: Notifications

    /// Another account's database has no subscription of ours, so what's remembered as saved
    /// is forgotten. Only when the account really is another: iOS posts the change at most
    /// launches with the account the same, and forgetting then saved both again each time
    /// (seen on the device: "subscribed to withdrawals" twice, 10 s apart).
    private func forgetSubscriptionsIfTheAccountIsAnother() async {
        let now = try? await CKContainer(identifier: Self.container).userRecordID().recordName
        let before = UserDefaults.standard.string(forKey: "attention.account")
        guard AttentionNotice.accountIsAnother(before: before, now: now) else {
            if before == nil, let now { UserDefaults.standard.set(now, forKey: "attention.account") }
            return
        }
        UserDefaults.standard.set(now, forKey: "attention.account")
        UserDefaults.standard.removeObject(forKey: AttentionNotice.subscribedKey)
        UserDefaults.standard.removeObject(forKey: AttentionNotice.withdrawalKey)
        notifications.subscribed = false
    }

    /// Asks, once per run, whether Rap may notify: after the Macs have been looked for, not at
    /// launch. Then reads what the answer is.
    private func askToNotify() async {
        guard link != nil, !asked else { return }
        asked = true
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        await checkNotifications()
    }

    /// How notifications stand now, read from the system: whether they're allowed (it can be
    /// changed in Settings at any time), and registered again if that hasn't succeeded yet.
    private func checkNotifications() async {
        guard link != nil else { return }
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        notifications.allowed = AttentionNotice.allowed(authorized: status == .authorized || status == .provisional || status == .ephemeral,
                                                        denied: status == .denied)
        if notifications.registered != true { UIApplication.shared.registerForRemoteNotifications() }
    }

    /// Asks iCloud to push when a Mac makes an attention record. Saved once per account and
    /// subscription id; tried again at each refresh until it's saved (the Mac's zone must exist
    /// first, and the account must be there).
    private func subscribe() async {
        guard let store, link?.account == .available, !subscribing, !notifications.subscribed else { return }
        subscribing = true
        defer { subscribing = false }
        let sub = CKQuerySubscription(recordType: CloudKitRegistryStore.attentionType, predicate: NSPredicate(value: true),
                                      subscriptionID: AttentionNotice.subscription, options: [.firesOnRecordCreation])
        sub.zoneID = await store.registryZoneID
        let info = CKSubscription.NotificationInfo()
        // The Mac's name is the one thing the record says in the open.
        info.alertLocalizationKey = AttentionNotice.alertKey
        info.alertLocalizationArgs = ["hostName"]
        info.soundName = "default"
        info.category = AttentionNotice.category
        // The conversation's id comes in the push, so a tap knows where to go by itself.
        info.desiredKeys = [CloudKitRegistryStore.attentionSessionKey]
        sub.notificationInfo = info
        do {
            // The ids before this one go with it: two would notify twice. One that isn't
            // there fails for itself alone, which is fine.
            let (saved, _) = try await store.database.modifySubscriptions(saving: [sub], deleting: AttentionNotice.retired)
            if case .failure(let error)? = saved[sub.subscriptionID] { throw error }
            AttentionNotice.retired.forEach { UserDefaults.standard.removeObject(forKey: "attention.subscribed." + $0) }
            UserDefaults.standard.set(true, forKey: AttentionNotice.subscribedKey)
            notifications.subscribed = true
            notifications.problem = nil
            // Whose database it was saved in, to know a different account when one comes.
            if let account = try? await CKContainer(identifier: Self.container).userRecordID().recordName {
                UserDefaults.standard.set(account, forKey: "attention.account")
            }
        } catch {
            notifications.problem = "Notifications aren't set up yet: \(error.localizedDescription)"
        }
    }

    /// Asks iCloud for a silent push when an attention record is deleted (its request was
    /// answered on the Mac, or withdrawn). Saved and remembered as the other one is. If it
    /// can't be saved, notifications still arrive; they're taken down when the app is next
    /// opened, as before.
    private func subscribeToWithdrawals() async {
        guard let store, link?.account == .available, !subscribingToWithdrawals,
              !UserDefaults.standard.bool(forKey: AttentionNotice.withdrawalKey) else { return }
        subscribingToWithdrawals = true
        defer { subscribingToWithdrawals = false }
        let sub = CKQuerySubscription(recordType: CloudKitRegistryStore.attentionType, predicate: NSPredicate(value: true),
                                      subscriptionID: AttentionNotice.withdrawal, options: [.firesOnRecordDeletion])
        sub.zoneID = await store.registryZoneID
        let info = CKSubscription.NotificationInfo()
        info.shouldSendContentAvailable = true   // nothing shown, nothing heard
        sub.notificationInfo = info
        do {
            let (saved, _) = try await store.database.modifySubscriptions(saving: [sub], deleting: [])
            if case .failure(let error)? = saved[sub.subscriptionID] { throw error }
            UserDefaults.standard.set(true, forKey: AttentionNotice.withdrawalKey)
#if DEBUG
            PhoneLog.note("subscribed to withdrawals")
#endif
        } catch {
#if DEBUG
            PhoneLog.note("couldn't subscribe to withdrawals: \(error.localizedDescription)")
#endif
        }
    }

    /// The notifications on show that came from an attention record: record → identifier.
    private func shownAttentions() async -> [String: String] {
        var shown: [String: String] = [:]
        for n in await UNUserNotificationCenter.current().deliveredNotifications() {
            let info = n.request.content.userInfo
            guard info[AttentionNotice.recordKey] == nil,
                  let record = (CKNotification(fromRemoteNotificationDictionary: info) as? CKQueryNotification)?.recordID?.recordName
            else { continue }
            shown[record] = n.request.identifier
        }
        return shown
    }

    /// A silent push said this record was deleted: its notification comes down now, with the
    /// app in the background. Nothing is read from iCloud and the link isn't touched.
    /// True when there was one to take down.
    func withdrawn(record: String) async -> Bool {
        let gone = AttentionNotice.withdrawn(record: record, shown: await shownAttentions())
#if DEBUG
        PhoneLog.note("withdrawn \(record.suffix(8)): \(gone.isEmpty ? "no notification of it on show" : "its notification taken down")")
#endif
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: gone)
        return !gone.isEmpty
    }

    /// The requests waiting on this phone's answer, read from iCloud now.
    private func waiting() async -> [AttentionNotice.Waiting] {
        guard let link else { return [] }
        await link.refreshAttentions()
        let waiting = link.attentions.map { AttentionNotice.Waiting(record: $0.attention.recordName, mac: $0.attention.hostID, session: $0.attention.sessionID) }
        let kept = AttentionNotice.remember(waiting, in: seen, order: seenOrder)
        if kept.order != seenOrder {
            (seen, seenOrder) = kept
            UserDefaults.standard.set(seen, forKey: "attention.seen")
            UserDefaults.standard.set(seenOrder, forKey: "attention.seenOrder")
        }
        return waiting
    }

    /// A notification was tapped: show its conversation, or its Mac's list when the request
    /// no longer waits.
    func open(record: String, session: String? = nil) async {
#if DEBUG
        PhoneLog.note("tapped \(record.suffix(8)) session \(session ?? "not in the push")")
#endif
        if let target = AttentionNotice.target(record: record, session: session) {
            opening = target
            return
        }
        let waiting = await waiting()
        opening = AttentionNotice.target(record: record, waiting: waiting, seen: seen)
    }

    /// Takes down the notifications whose requests no longer wait: answered in the app or on
    /// the Mac, they'd otherwise sit in Notification Center offering an answer nobody needs.
    private func clearAnswered() async {
        guard link != nil else { return }
        let center = UNUserNotificationCenter.current()
        let shown = await shownAttentions()
        // Read even with nothing shown: it's also when the requests waiting are remembered.
        let waiting = await waiting()
        guard !shown.isEmpty else { return }
        let gone = AttentionNotice.stale(shown: Array(shown.keys), waiting: waiting)
        center.removeDeliveredNotifications(withIdentifiers: gone.compactMap { shown[$0] })
    }
}
