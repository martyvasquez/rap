import Foundation

/// Where a notification leads: the Mac that asked and, when the request is still waiting, the
/// conversation it asked in.
nonisolated struct AttentionTarget: Equatable, Sendable {
    var mac: String
    var session: String?
}

/// What the phone's notifications are called, and how one is read (docs/IPHONE-MILESTONE-1.md,
/// step G). The push itself says only which record in iCloud was made: what's asked stays
/// sealed for this device, so the notification names the Mac and nothing more.
nonisolated enum AttentionNotice {
    /// Rap's own subscription in the owner's iCloud database. Subscriptions belong to the
    /// account's database and not to an app: another app's id here would overwrite that app's
    /// subscription (the link's test app uses `maclink-attention-v2`).
    ///
    /// v2 (2026-12-23) asks for the record's conversation id in the push (rap-link 0.3.3
    /// writes it in the open). A saved subscription doesn't pick up new keys, so the id
    /// changed, and the ones before it are deleted when it's saved.
    static let subscription = "rap-attention-v2"
    static let retired = ["rap-attention-v1"]
    /// A second one, silent, for a record's deletion: the Mac deletes the record when its
    /// request is answered there or withdrawn, and a creation-only subscription never says
    /// so. Its push wakes the app in the background to take that notification down.
    static let withdrawal = "rap-attention-withdrawn-v1"
    /// Remembered per subscription id, so a new id is saved even where an old one was.
    static var subscribedKey: String { "attention.subscribed." + subscription }
    static var withdrawalKey: String { "attention.subscribed." + withdrawal }

    /// Whether the iCloud account is a different one from the one the subscriptions were
    /// saved in. Not when it can't be read now (signed out, or no network: nothing can be
    /// saved then anyway, and it's asked again when the account is back), and not the
    /// first time it's read.
    static func accountIsAnother(before: String?, now: String?) -> Bool {
        guard let before, let now else { return false }
        return before != now
    }

    /// Which of the notifications shown (record → its identifier) to take down when a push
    /// says `record` was deleted: that record's, and nothing else.
    static func withdrawn(record: String, shown: [String: String]) -> [String] { shown[record].map { [$0] } ?? [] }
    static let category = "RAP_ATTENTION"
    /// For a notification the app posts itself (none now): the record and conversation it's about.
    static let recordKey = "rap.record"
    static let sessionKey = "rap.session"
    /// The alert's words, in Localizable.strings: iCloud fills in the Mac's name.
    static let alertKey = "%@ needs you"

    /// One request waiting, as the link lists it.
    struct Waiting: Equatable, Sendable {
        var record: String
        var mac: String
        var session: String
    }

    /// The Mac a record belongs to, from its name alone: `att_<the Mac's id>_<32 hex digits>`.
    /// Known even after the request was answered and its record is gone.
    static func mac(ofRecord name: String) -> String? {
        guard name.hasPrefix("att_") else { return nil }
        let rest = name.dropFirst(4)
        guard let cut = rest.lastIndex(of: "_") else { return nil }
        let mac = rest[..<cut], id = rest[rest.index(after: cut)...]
        guard mac.hasPrefix("host_"), !id.isEmpty, id.allSatisfy(\.isHexDigit) else { return nil }
        return String(mac)
    }

    /// Where a tap on the notification for `record` goes, known from the notification alone
    /// when the push says which conversation (`session`, from a Mac on rap-link 0.3.3): no
    /// look in iCloud, and right even after the request was answered. Nil when the push
    /// doesn't say, or the record's name isn't one of the link's.
    static func target(record: String, session: String?) -> AttentionTarget? {
        guard let session, session.hasPrefix("ses_"), let mac = mac(ofRecord: record) else { return nil }
        return AttentionTarget(mac: mac, session: session)
    }

    /// The same when the push doesn't say (an older Mac): the conversation when the request
    /// still waits, or when this phone saw it waiting earlier (`seen`: record → conversation);
    /// the Mac's list when all that's known is the Mac; nowhere in particular when the
    /// record's name isn't one of the link's.
    static func target(record: String, waiting: [Waiting], seen: [String: String] = [:]) -> AttentionTarget? {
        if let w = waiting.first(where: { $0.record == record }) { return AttentionTarget(mac: w.mac, session: w.session) }
        return mac(ofRecord: record).map { AttentionTarget(mac: $0, session: seen[record]) }
    }

    /// What to remember of the requests seen waiting, so a notification tapped after its
    /// request was answered still leads to its conversation: the newest `limit`.
    static func remember(_ waiting: [Waiting], in seen: [String: String], order: [String], limit: Int = 40) -> (seen: [String: String], order: [String]) {
        var seen = seen, order = order
        for w in waiting where seen[w.record] == nil {
            seen[w.record] = w.session
            order.append(w.record)
        }
        while order.count > limit { seen[order.removeFirst()] = nil }
        return (seen, order)
    }

    /// How the person answered when asked about notifications, as the line under the list
    /// needs it: nil while they haven't been asked.
    static func allowed(authorized: Bool, denied: Bool) -> Bool? { authorized ? true : denied ? false : nil }

    /// The notifications to take down: those already shown whose request no longer waits
    /// (answered here or on the Mac, withdrawn, or expired).
    static func stale(shown: [String], waiting: [Waiting]) -> [String] {
        let live = Set(waiting.map(\.record))
        return shown.filter { !live.contains($0) }
    }
}
