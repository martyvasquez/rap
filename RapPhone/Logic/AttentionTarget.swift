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
    static let subscription = "rap-attention-v1"
    /// Remembered per subscription id, so a new id is saved even where an old one was.
    static var subscribedKey: String { "attention.subscribed." + subscription }
    static let category = "RAP_ATTENTION"
    static let approve = "quick.approve"
    static let deny = "quick.deny"
    /// In a notification the app posts itself: the record the first one was about.
    static let recordKey = "rap.record"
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

    /// Where a tap on the notification for `record` goes: the conversation when the request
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
