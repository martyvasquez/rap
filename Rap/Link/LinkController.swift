import AppKit
import CloudKit
import Combine
import RapLinkCore
import RapLinkDiscovery
import RapLinkHost
import RapLinkQUIC

/// Rap as a Mac its owner's other devices can reach (docs/LINK.md): owns the link's host
/// (`LinkHost`, from rap-link) while Settings ▸ Devices is on. Off, as it is by default,
/// nothing here runs: no key is made, iCloud isn't asked, nothing listens.
///
/// There is no list of devices to approve. The link finds devices through the owner's private
/// iCloud database, which only devices signed in to that iCloud account can write to, so a
/// device that asks to connect is one of the owner's: Rap says yes for them.
final class LinkController: ObservableObject {
    static let shared = LinkController()

    static let enabledKey = "LinkEnabled"
    /// The iCloud container every app that takes part shares (today, the test apps' own).
    static let container = "iCloud.dev.maclink"

    /// The host's own account of itself; nil while it isn't running.
    @Published private(set) var status: LinkHost.Status?
    /// Why it isn't running though it's switched on.
    @Published private(set) var problem: String?
    @Published private(set) var isEnabled = UserDefaults.standard.bool(forKey: LinkController.enabledKey)

    private var link: LinkHost?
    private var service: LinkSessionService?
    private var statusTask: Task<Void, Never>?
    private var accountObserver: NSObjectProtocol?
    private var approving: Set<DeviceID> = []

    func setEnabled(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Self.enabledKey)
        isEnabled = on
        if on { start() } else { stop() }
    }

    /// At the end of launch.
    func startIfEnabled() {
        if isEnabled { start() }
    }

    /// ~/Library/Application Support/<bundle id>/Link: the trust file, the registry's cache, the log.
    private static let folder: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "com.martyvasquez.rap", isDirectory: true)
            .appendingPathComponent("Link", isDirectory: true)
    }()

    /// This build is signed to use iCloud (only Rap Debug is, for now). Without it CloudKit
    /// would stop the app.
    private static var signedForICloud: Bool {
        guard let task = SecTaskCreateFromSelf(nil),
              let services = SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-services" as CFString, nil) as? [String]
        else { return false }
        return services.contains("CloudKit")
    }

    private func start() {
        guard link == nil else { return }
        problem = nil
        guard Self.signedForICloud else {
            problem = "This build of Rap isn’t signed to use iCloud."
            return
        }
        do {
            try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            // This Mac's key for the link: in the login Keychain (the Secure Enclave when
            // there is one), under this app's own name. Debug and release are two Macs to a device.
            let bundle = Bundle.main.bundleIdentifier ?? "com.martyvasquez.rap"
            let key = try DeviceIdentityStore.loadOrCreate(store: KeychainSecretStore(service: bundle + ".link", dataProtection: false))
            let registry = CloudKitRegistryStore(containerID: Self.container,
                                                 cacheURL: Self.folder.appendingPathComponent("registry-cache.plist"))
            let service = LinkSessionService(hosted: {
                let store = ProjectStore.shared
                return store.projects.flatMap { project in
                    project.tabs.flatMap(\.panes).compactMap { pane in
                        pane.conversation.map {
                            HostedConversation(conversation: $0, project: store.displayName(project), projectName: project.name)
                        }
                    }
                }
            })
            service.start()
            var name = Host.current().localizedName ?? "Mac"
            #if DEBUG
            name += " (Rap Debug)"
            #endif
            let config = LinkHost.Configuration(name: name,
                                                platform: "macOS \(ProcessInfo.processInfo.operatingSystemVersion.majorVersion)",
                                                trustURL: Self.folder.appendingPathComponent("trust.json"))
            let link = LinkHost(configuration: config, signer: key, store: registry, sessions: service, attention: service,
                                log: { LinkController.log($0) })
            self.link = link
            self.service = service
            // A request that starts or stops waiting is told to an away device now, not at
            // the link's next look.
            service.attentionChanged = { Task { await link.attentionChanged() } }
            statusTask = Task { [weak self] in
                for await status in link.statuses { self?.took(status, from: link) }
            }
            Task { [weak self] in
                await link.start()
                self?.took(await link.status, from: link)
            }
            accountObserver = NotificationCenter.default.addObserver(forName: .CKAccountChanged, object: nil, queue: .main) { _ in
                Task { await link.accountChanged() }
            }
        } catch {
            problem = "\(error)"
        }
    }

    private func stop() {
        statusTask?.cancel()
        statusTask = nil
        if let accountObserver { NotificationCenter.default.removeObserver(accountObserver) }
        accountObserver = nil
        service?.stop()
        service = nil
        approving = []
        if let link { Task { await link.stop() } }
        link = nil
        status = nil
        problem = nil
    }

    /// Quitting: devices are told Rap is going (so they don't wait out a timeout), before the
    /// agents are stopped. Holds the main thread about a third of a second, a second and a
    /// half at most.
    func stopForQuit() {
        guard let link else { return }
        self.link = nil
        statusTask?.cancel()
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            await link.stop()
            done.signal()
        }
        _ = done.wait(timeout: .now() + 1.5)
    }

    private func took(_ status: LinkHost.Status, from link: LinkHost) {
        guard self.link === link else { return }
        self.status = status
        // A device asking is one of the owner's (see above): yes, without asking.
        for d in status.devices where d.trust == .pending && !approving.contains(d.id) {
            approving.insert(d.id)
            Task { [weak self] in
                do {
                    try await link.approve(d.id)
                    LinkController.log("approved \(d.name) (\(d.platform)): signed in to this iCloud account")
                } catch {
                    LinkController.log("could not approve \(d.name): \(error)")
                }
                self?.approving.remove(d.id)
            }
        }
    }

    /// A device connected now, for Settings ▸ Devices.
    struct ConnectedDevice: Identifiable, Equatable {
        let id: String
        let name: String
        /// What the device said it runs ("iOS 27.2", "iPadOS 27", "macOS 27").
        let platform: String
        /// Its app is in the background.
        let away: Bool

        var symbol: String {
            let p = platform.lowercased()
            if p.hasPrefix("ipados") { return "ipad" }
            if p.hasPrefix("macos") { return "laptopcomputer" }
            if p.hasPrefix("ios") { return "iphone" }
            return "macbook.and.iphone"
        }
    }

    /// The devices connected now, one row each however many connections a device holds, in
    /// the order they came.
    var connectedDevices: [ConnectedDevice] {
        var found: [ConnectedDevice] = []
        for c in status?.connections ?? [] where c.trust == .trusted {
            let record = status?.devices.first { $0.id == c.deviceID }
            let id = c.deviceID.map { "\($0)" } ?? c.id.uuidString
            if let at = found.firstIndex(where: { $0.id == id }) {
                // In front on any connection is in front.
                if !c.away, found[at].away {
                    found[at] = ConnectedDevice(id: id, name: found[at].name, platform: found[at].platform, away: false)
                }
                continue
            }
            found.append(ConnectedDevice(id: id, name: c.deviceName ?? record?.name ?? "A device",
                                         platform: record?.platform ?? "", away: c.away))
        }
        return found
    }

    /// The link's own diagnostics (never addresses, keys or what a conversation says), newest
    /// megabyte kept.
    nonisolated static func log(_ line: String) {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "com.martyvasquez.rap", isDirectory: true)
            .appendingPathComponent("Link/link.log")
        let entry = Data("\(Date().formatted(.iso8601)) \(line)\n".utf8)
        if let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int, size > 1_000_000 {
            try? FileManager.default.removeItem(at: url)
        }
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile()
            h.write(entry)
            try? h.close()
        } else {
            FileManager.default.createFile(atPath: url.path, contents: entry, attributes: [.posixPermissions: 0o600])
        }
    }
}
