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

    init(host: LinkedHost) {
        id = host.id
        self.host = host
        // Every update from the Mac, after the link has applied it.
        host.onUpdate = { [weak self, weak host] update in self?.sessions.take(update, from: host?.connection) }
        // Already signed in before anyone listened: ask now.
        sessions.take(.state(host.state), from: host.connection)
        if host.state == .connected { sessions.take(.sessionsChanged, from: host.connection) }
    }

    init(sample name: String, connection: HostConnection) {
        id = "sample"
        host = nil
        sampleName = name
        Task { [weak self] in
            for await update in connection.updates {
                guard let self else { return }
                if case .state(let s) = update { self.sampleState = s }
                self.sessions.take(update, from: connection)
            }
        }
        sampleState = .connected
        sessions.take(.sessionsChanged, from: connection)
    }

    var name: String { host?.displayName ?? sampleName }
    var state: HostConnection.State { host?.state ?? sampleState }

    /// False once the Mac has said which contracts it speaks and Rap's isn't one (another app
    /// of the owner's using the same link). Unknown until the first sign-in: shown meanwhile.
    var speaksRap: Bool { host?.contracts.map { $0.contains(SessionContract.id) } ?? true }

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
        var subscribed = UserDefaults.standard.bool(forKey: AttentionNotice.subscribedKey)
        var problem: String?
    }
    var notifications = Notifications()
    private var subscribing = false
    /// Where a tapped notification leads, until the list has gone there.
    var opening: AttentionTarget?
    private var loaded = false

    /// The Macs to list: those that run Rap, or haven't said yet.
    var shown: [PhoneMac] { macs.filter(\.speaksRap) }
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
            Task { macs = [await SampleMac.start()] }
            return
        }
#endif
        guard let link else { return }
        link.onHostsChanged = { [weak self] in self?.sync() }
        link.onRefresh = { [weak self] in
            self?.sync()
            Task { await self?.subscribe() }
        }
        link.load()
        NotificationCenter.default.addObserver(forName: .CKAccountChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                // Another account's database has no subscription of ours.
                UserDefaults.standard.removeObject(forKey: AttentionNotice.subscribedKey)
                self?.notifications.subscribed = false
                await self?.link?.accountChanged()
                self?.sync()
            }
        }
    }

    /// One `PhoneMac` per Mac the link knows, in the link's order.
    private func sync() {
        guard let link else { return }
        macs = link.hosts.map { h in macs.first { $0.host === h } ?? PhoneMac(host: h) }
    }

    func cameToFront() {
        link?.didEnterForeground()
        Task { await clearAnswered() }
    }
    func wentAway() { link?.didEnterBackground() }

    /// Pulled down: read iCloud again and check every connection now.
    func refresh() async { await link?.checkAll() }

    // MARK: Notifications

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
        sub.notificationInfo = info
        do {
            let (saved, _) = try await store.database.modifySubscriptions(saving: [sub], deleting: [])
            if case .failure(let error)? = saved[sub.subscriptionID] { throw error }
            UserDefaults.standard.set(true, forKey: AttentionNotice.subscribedKey)
            notifications.subscribed = true
            notifications.problem = nil
        } catch {
            notifications.problem = "Notifications aren't set up yet: \(error.localizedDescription)"
        }
    }

    /// The requests waiting on this phone's answer, read from iCloud now.
    private func waiting() async -> [AttentionNotice.Waiting] {
        guard let link else { return [] }
        await link.refreshAttentions()
        return link.attentions.map { .init(record: $0.attention.recordName, mac: $0.attention.hostID, session: $0.attention.sessionID) }
    }

    /// A notification's Approve or Deny: the choice the Mac named for it, sent through iCloud.
    /// When there's none to send (the Mac named none, or the request is gone), says so, and a
    /// tap on that leads to the conversation.
    func answer(record: String, approve: Bool) async {
        guard let link else { return }
        if await link.answerFromNotification(recordName: record, quick: approve ? .approve : .deny) { return }
        let content = UNMutableNotificationContent()
        content.title = "Not answered"
        content.body = link.attentionError ?? "This one has to be answered in Rap."
        content.userInfo = [AttentionNotice.recordKey: record]
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "unanswered." + record, content: content, trigger: nil))
    }

    /// A notification was tapped: show its conversation, or its Mac's list when the request
    /// no longer waits.
    func open(record: String) async {
        opening = AttentionNotice.target(record: record, waiting: await waiting())
    }

    /// Takes down the notifications whose requests no longer wait: answered in the app or on
    /// the Mac, they'd otherwise sit in Notification Center offering an answer nobody needs.
    private func clearAnswered() async {
        guard link != nil else { return }
        let center = UNUserNotificationCenter.current()
        var shown: [String: String] = [:]   // record → the notification's identifier
        for n in await center.deliveredNotifications() {
            let info = n.request.content.userInfo
            guard info[AttentionNotice.recordKey] == nil,
                  let record = (CKNotification(fromRemoteNotificationDictionary: info) as? CKQueryNotification)?.recordID?.recordName
            else { continue }
            shown[record] = n.request.identifier
        }
        guard !shown.isEmpty else { return }
        let gone = AttentionNotice.stale(shown: Array(shown.keys), waiting: await waiting())
        center.removeDeliveredNotifications(withIdentifiers: gone.compactMap { shown[$0] })
    }
}
