import AppKit
import Combine

/// The notifications dropdown's list (docs/ACTIVITY.md): conversations that
/// finished, failed or need you while you weren't looking at them. One
/// entry per pane, the latest news; it goes once the pane is focused.
/// Each kind has its own sound.
final class ActivityCenter: ObservableObject {
    static let shared = ActivityCenter()

    typealias Kind = Conversation.Alert

    /// The dropdown's groups: the notifications, then what's still working.
    enum Section: Hashable {
        case alert(Kind)
        case working

        var title: String {
            switch self {
            case .alert(let kind): kind.title
            case .working: "Working"
            }
        }
    }

    /// A row of the dropdown, with where it goes. `date`: when the
    /// notification came, or when a working turn started.
    struct Entry: Identifiable {
        let section: Section
        let date: Date
        let place: Place
        var id: UUID { place.paneID }
        var project: Project? { place.project }
        var tab: Tab? { place.tab }
        var pane: Pane? { place.pane }
        var isLive: Bool { place.isLive }
        var title: String {
            if let c = pane?.conversation { return c.displayTitle }
            return pane?.terminalName ?? "Terminal"
        }
        /// A terminal's program and what it says, for the second line.
        var detail: String? { pane?.terminal?.statusLine }
    }

    /// Where a pane is.
    struct Place {
        weak var project: Project?
        weak var tab: Tab?
        weak var pane: Pane?
        let paneID: UUID

        /// Still there: its pane in its tab, its tab in its project.
        var isLive: Bool {
            guard let project, let tab, let pane else { return false }
            return project.tabs.contains { $0 === tab } && tab.panes.contains { $0 === pane }
        }
    }

    @Published private(set) var list = NotificationList()
    private var places: [UUID: Place] = [:]
    private var watched: [UUID: [AnyCancellable]] = [:]

    /// Whether the pane is in front of you now: the active pane of the
    /// selected tab, in the key window, with Rap active. Set by AppDelegate.
    var isFocused: (_ pane: UUID) -> Bool = { _ in false }

    /// Listens to a conversation in a pane (Project.setContent).
    func watch(_ conversation: Conversation, in pane: Pane, of tab: Tab, project: Project) {
        places[pane.id] = Place(project: project, tab: tab, pane: pane, paneID: pane.id)
        let id = pane.id
        watched[id] = [
            conversation.alerts.sink { [weak self] kind in
                guard let self, self.places[id]?.isLive == true else { return }
                if self.list.report(kind, pane: id, focused: self.isFocused(id)) { Sounds.play(kind) }
            },
            // Working comes and goes with the turn; a new turn makes the last one's news stale.
            conversation.$phase.removeDuplicates().dropFirst().sink { [weak self] phase in
                guard let self else { return }
                if phase == .working { self.list.seen(id) } else { self.objectWillChange.send() }
            },
        ]
    }

    /// Listens to what a program in a terminal pane reports (OSC 7501).
    func watch(_ session: TerminalSession, in pane: Pane, of tab: Tab, project: Project) {
        places[pane.id] = Place(project: project, tab: tab, pane: pane, paneID: pane.id)
        let id = pane.id
        watched[id] = [
            session.alerts.sink { [weak self] kind in
                guard let self, self.places[id]?.isLive == true else { return }
                if self.list.report(kind, pane: id, focused: self.isFocused(id)) { Sounds.play(kind) }
            },
            session.$status.map(\.summary).removeDuplicates().dropFirst().sink { [weak self] summary in
                guard let self else { return }
                if summary == .working { self.list.seen(id) } else { self.objectWillChange.send() }
            },
        ]
    }

    /// The pane was focused: its notification goes (and a terminal's done
    /// and error records, which have now been seen).
    func seen(_ pane: UUID) {
        if list.items.contains(where: { $0.pane == pane }) { list.seen(pane) }
        places[pane]?.pane?.terminal?.statusSeen()
    }

    /// Forgets panes and tabs that closed.
    func prune() {
        let live = Set(places.filter { $0.value.isLive }.keys)
        guard live.count != places.count else { return }
        places = places.filter { live.contains($0.key) }
        watched = watched.filter { live.contains($0.key) }
        list.keep(live)
    }

    /// The notifications (not what's working): what the eye counts.
    var entries: [Entry] { list.items.compactMap(entry) }

    private func entry(_ item: NotificationList.Item) -> Entry? {
        guard let place = places[item.pane], place.isLive else { return nil }
        return Entry(section: .alert(item.kind), date: item.date, place: place)
    }

    /// Conversations and terminal programs working now that have no
    /// notification (one asking you is under Attention), longest running first.
    var working: [Entry] {
        let noted = Set(list.items.map(\.pane))
        return places.values
            .filter { !noted.contains($0.paneID) && $0.isLive && $0.pane?.isWorking == true }
            .map { p in
                let since = p.pane?.conversation?.turnStarted ?? p.pane?.terminal?.workingSince
                return Entry(section: .working, date: since ?? Date(), place: p)
            }
            .sorted { $0.date < $1.date }
    }

    /// For the dropdown: the notifications, most urgent kind first and
    /// newest first within it, then what's working.
    var groups: [(section: Section, entries: [Entry])] {
        let alerts = list.grouped { entry($0) != nil }.map { (Section.alert($0.kind), $0.items.compactMap(entry)) }
        let busy = working
        return busy.isEmpty ? alerts : alerts + [(.working, busy)]
    }

    /// The entry ⌘`n` goes to while the dropdown is open: the nth row, as listed.
    func entry(number n: Int) -> Entry? {
        let rows = groups.flatMap(\.entries)
        return rows.indices.contains(n - 1) ? rows[n - 1] : nil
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
