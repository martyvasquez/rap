import AppKit
import Combine

/// The notifications dropdown's list (docs/ACTIVITY.md): conversations that
/// finished, failed or need you while you weren't looking at them. One
/// entry per pane, the latest news; it goes once the pane is focused.
/// Each kind has its own sound.
final class ActivityCenter: ObservableObject {
    static let shared = ActivityCenter()

    typealias Kind = Conversation.Alert

    /// A notification with where it goes.
    struct Entry: Identifiable {
        let item: NotificationList.Item
        let place: Place
        var id: UUID { item.pane }
        var kind: Kind { item.kind }
        var date: Date { item.date }
        var project: Project? { place.project }
        var tab: Tab? { place.tab }
        var pane: Pane? { place.pane }
        var isLive: Bool { place.isLive }
        var title: String { pane?.conversation?.displayTitle ?? "Conversation" }
    }

    /// Where a pane is.
    struct Place {
        weak var project: Project?
        weak var tab: Tab?
        weak var pane: Pane?

        /// Still there: its pane in its tab, its tab in its project.
        var isLive: Bool {
            guard let project, let tab, let pane else { return false }
            return project.tabs.contains { $0 === tab } && tab.panes.contains { $0 === pane }
        }
    }

    @Published private(set) var list = NotificationList()
    private var places: [UUID: Place] = [:]
    private var watched: [UUID: AnyCancellable] = [:]

    /// Whether the pane is in front of you now: the active pane of the
    /// selected tab, in the key window, with Rap active. Set by AppDelegate.
    var isFocused: (_ pane: UUID) -> Bool = { _ in false }

    /// Listens to a conversation in a pane (Project.setContent).
    func watch(_ conversation: Conversation, in pane: Pane, of tab: Tab, project: Project) {
        places[pane.id] = Place(project: project, tab: tab, pane: pane)
        let id = pane.id
        watched[id] = conversation.alerts.sink { [weak self] kind in
            guard let self, self.places[id]?.isLive == true else { return }
            if self.list.report(kind, pane: id, focused: self.isFocused(id)) { Sounds.play(kind) }
        }
    }

    /// The pane was focused: its notification goes.
    func seen(_ pane: UUID) {
        if list.items.contains(where: { $0.pane == pane }) { list.seen(pane) }
    }

    /// Forgets panes and tabs that closed.
    func prune() {
        let live = Set(places.filter { $0.value.isLive }.keys)
        guard live.count != places.count else { return }
        places = places.filter { live.contains($0.key) }
        watched = watched.filter { live.contains($0.key) }
        list.keep(live)
    }

    var entries: [Entry] { list.items.compactMap(entry) }

    private func entry(_ item: NotificationList.Item) -> Entry? {
        guard let place = places[item.pane], place.isLive else { return nil }
        return Entry(item: item, place: place)
    }

    /// For the dropdown: entries matching `filter`, most urgent kind first, newest first within it.
    func groups(filter: String) -> [(kind: Kind, entries: [Entry])] {
        let q = filter.trimmingCharacters(in: .whitespaces)
        return list.grouped { item in
            guard let e = entry(item) else { return false }
            return q.isEmpty || e.title.localizedCaseInsensitiveContains(q) || (e.project?.name.localizedCaseInsensitiveContains(q) ?? false)
        }
        .map { ($0.kind, $0.items.compactMap(entry)) }
    }

    var count: Int { entries.count }
}

extension Conversation.Alert {
    var title: String {
        switch self {
        case .done: "Done"
        case .error: "Error"
        case .attention: "Attention"
        }
    }

    var key: String {
        switch self {
        case .done: "done"
        case .error: "error"
        case .attention: "attention"
        }
    }
}

/// Each kind's sound: a macOS system sound, or none. In Settings ▸ Notifications.
enum Sounds {
    static let none = "None"

    /// The system's alert sounds (Glass, Ping, …).
    static let available: [String] = {
        let dirs = ["/System/Library/Sounds", "/Library/Sounds", (NSHomeDirectory() as NSString).appendingPathComponent("Library/Sounds")]
        var names = Set<String>()
        for dir in dirs {
            for f in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] {
                let ext = (f as NSString).pathExtension.lowercased()
                if ["aiff", "aif", "wav", "caf", "m4a", "mp3"].contains(ext) { names.insert((f as NSString).deletingPathExtension) }
            }
        }
        return names.sorted()
    }()

    static let defaults: [Conversation.Alert: String] = [.done: "Glass", .error: "Basso", .attention: "Ping"]

    static func name(for kind: Conversation.Alert) -> String {
        UserDefaults.standard.string(forKey: key(for: kind)) ?? defaults[kind] ?? none
    }

    static func setName(_ name: String, for kind: Conversation.Alert) {
        UserDefaults.standard.set(name, forKey: key(for: kind))
    }

    static let volumeKey = "SoundVolume"
    static let defaultVolume = 0.6

    /// 0–1.
    static var volume: Double {
        UserDefaults.standard.object(forKey: volumeKey) == nil ? defaultVolume : UserDefaults.standard.double(forKey: volumeKey)
    }

    static func key(for kind: Conversation.Alert) -> String { "Sound.\(kind.key)" }

    static func play(_ kind: Conversation.Alert) { play(named: name(for: kind)) }

    private static var playing: NSSound?

    static func play(named name: String) {
        guard name != none, let sound = NSSound(named: NSSound.Name(name))?.copy() as? NSSound else { return }
        sound.volume = Float(volume)
        playing?.stop()
        playing = sound
        sound.play()
    }
}
