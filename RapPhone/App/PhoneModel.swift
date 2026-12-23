import CloudKit
import Foundation
import Observation
import RapLinkClient
import RapLinkCore
import RapLinkDiscovery
import RapSessionContract
import UIKit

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
    private(set) var macs: [PhoneMac] = []
    private var loaded = false

    /// The Macs to list: those that run Rap, or haven't said yet.
    var shown: [PhoneMac] { macs.filter(\.speaksRap) }
    var account: AccountState? { link?.account }
    /// Looked in iCloud at least once.
    var looked: Bool { link == nil || link?.lastRefresh != nil || link?.refreshError != nil }
    var problem: String? { link?.setupError ?? link?.refreshError }

    init() {
#if DEBUG
        if SampleMac.wanted { link = nil; return }
#endif
        // A copy of the registry on disk, so a launch reads only what changed (without it, the
        // zone's whole history: 7–9 s on a device).
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = CloudKitRegistryStore(containerID: Self.container, cacheURL: folder.appendingPathComponent("registry-cache.plist"))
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
        link.onRefresh = { [weak self] in self?.sync() }
        link.load()
        NotificationCenter.default.addObserver(forName: .CKAccountChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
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

    func cameToFront() { link?.didEnterForeground() }
    func wentAway() { link?.didEnterBackground() }

    /// Pulled down: read iCloud again and check every connection now.
    func refresh() async { await link?.checkAll() }
}
