import Foundation

/// The rules of the notifications dropdown, kept apart from the views and
/// projects so they can be tested: one notification per pane (the latest
/// news), none for a pane you're looking at (its sound still plays), gone
/// once you look at it, and one sound for several that come at once.
struct NotificationList {
    typealias Kind = Conversation.Alert

    struct Item: Equatable {
        let pane: UUID
        let kind: Kind
        let date: Date
    }

    /// Kinds in the dropdown's order: most urgent first.
    static let order: [Kind] = [.attention, .error, .done]
    /// Sounds closer together than this play once.
    static let soundGap: TimeInterval = 0.6

    /// Newest first.
    private(set) var items: [Item] = []
    private var lastSound = Date.distantPast

    /// News from a pane. True when a sound should play.
    mutating func report(_ kind: Kind, pane: UUID, focused: Bool, now: Date = Date()) -> Bool {
        items.removeAll { $0.pane == pane }
        // You're looking at it: the sound tells you, nothing to list (and
        // older news is stale).
        if !focused { items.insert(Item(pane: pane, kind: kind, date: now), at: 0) }
        guard now.timeIntervalSince(lastSound) >= Self.soundGap else { return false }
        lastSound = now
        return true
    }

    /// The pane was focused.
    mutating func seen(_ pane: UUID) { items.removeAll { $0.pane == pane } }

    /// Only these panes are still open.
    mutating func keep(_ panes: Set<UUID>) { items.removeAll { !panes.contains($0.pane) } }

    /// Grouped by kind in `order`, newest first in each.
    func grouped(where include: (Item) -> Bool = { _ in true }) -> [(kind: Kind, items: [Item])] {
        let shown = items.filter(include)
        return Self.order.compactMap { kind in
            let list = shown.filter { $0.kind == kind }
            return list.isEmpty ? nil : (kind, list)
        }
    }
}
