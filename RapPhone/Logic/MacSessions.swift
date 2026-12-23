import Foundation
import Observation
import RapLinkCore
import RapSessionContract

/// What the phone's logic needs of a connection to a Mac. `HostConnection` is one; so is the
/// client `LoopbackLink` gives a test.
nonisolated protocol MacLink: Sendable {
    func call(_ request: Data, timeout: Duration?) async throws -> Data
    @discardableResult func attach(_ id: SessionID, afterSeq: UInt64?) async throws -> AttachResult
    func detach(_ id: SessionID) async throws
}

extension HostConnection: MacLink {}

/// One Mac's conversations as the phone lists them: asked for when the link says they changed
/// (at sign-in, and whenever one opens, closes, is renamed, starts working or waits), in the
/// Mac's own order. No attach is needed for the list: a summary carries the phase and whether
/// the conversation is waiting on its person.
///
/// Fed every update from the Mac's connection (`take`). It has no screen and no iCloud, so
/// Rap's tests run it against the Mac's real `LinkSessionService` (PhoneListTests).
@Observable final class MacSessions {
    /// A project's conversations, as the Mac names and orders them.
    struct Project: Identifiable, Equatable {
        var name: String
        var conversations: [WireSummary]
        var id: String { name }
    }

    /// The last list the Mac gave. Kept while the Mac can't be reached (see `connected`).
    private(set) var conversations: [WireSummary] = []
    /// The Mac app's run the list came from. A different one means every conversation's log
    /// was made again (docs/LINK.md).
    private(set) var launch: String?
    /// A list has come from this Mac since the app started.
    private(set) var listed = false
    /// Signed in to the Mac now. False while dialling, waiting to redial or not approved:
    /// the list is then as it last was.
    private(set) var connected = false
    /// Why the last ask for the list failed; nil once one succeeds.
    private(set) var problem: String?

    /// How long before asking again after a failed ask, and how many times in a row.
    @ObservationIgnored var retryDelay: Duration = .seconds(2)
    @ObservationIgnored var retries = 3

    /// The connection the last update came from; what the conversations ask through.
    @ObservationIgnored private(set) var link: (any MacLink)?
    /// The conversations opened on this phone, by session id. Only these are attached.
    @ObservationIgnored private var followed: [String: PhoneConversation] = [:]
    /// Left a moment ago, newest last: not attached, but kept as built, so coming back (from
    /// the list, or a notification's tap) shows it at once and asks only for what was missed.
    @ObservationIgnored private var kept: [PhoneConversation] = []
    @ObservationIgnored var keeps = 3
    /// What happened and when, for whoever keeps a log (the app, in Debug builds). Ids, states
    /// and counts: never what a conversation says.
    @ObservationIgnored var trace: ((String) -> Void)?

    @ObservationIgnored private var asking = false
    @ObservationIgnored private var askAgain = false

    var projects: [Project] {
        var out: [Project] = []
        for c in conversations {
            if let i = out.firstIndex(where: { $0.name == c.project }) { out[i].conversations.append(c) }
            else { out.append(Project(name: c.project, conversations: [c])) }
        }
        return out
    }

    /// How many conversations are waiting on their person.
    var waiting: Int { conversations.count { $0.waiting } }

    /// Every update from the Mac's connection, in order. `link` is the connection it came from.
    func take(_ update: HostConnection.Update, from link: (any MacLink)?) {
        if let link { self.link = link }
        switch update {
        case .state(let s):
            trace?("state \(s)")
            connected = s == .connected
        case .sessionsChanged:
            connected = true
            if let link { refresh(link) }
            followed.values.forEach { $0.connected() }
        case .attached(let r):
            trace?("attached \(r.sessionID.rawValue) from #\(r.replayFrom)\(r.truncated ? " truncated" : "")\(followed[r.sessionID.rawValue] == nil ? " (not open)" : "")")
            if let c = followed[r.sessionID.rawValue] {
                c.took(r)
            } else if let link {
                // The link reattached, by itself, a conversation followed in an earlier run of
                // the app. Nobody has it open now: only what's opened is attached.
                Task { try? await link.detach(r.sessionID) }
            }
        case .event(let e):
            followed[e.sessionID.rawValue]?.took(e)
        case .gap(let id, _, _):
            trace?("gap \(id.rawValue)")
            followed[id.rawValue]?.gap()
        default:
            break
        }
    }

    // MARK: Following

    /// The conversation, followed from now until `close`. The same object while it's open.
    func open(_ id: String) -> PhoneConversation {
        if let c = followed[id] { return c }
        if let i = kept.firstIndex(where: { $0.id == id }) {
            let c = kept.remove(at: i)
            followed[id] = c
            trace?("open \(id) again, \(c.transcript.items.count) items held")
            c.resume()
            return c
        }
        let c = PhoneConversation(id: id, summary: conversations.first { $0.id == id }, mac: self)
        followed[id] = c
        trace?("open \(id) from the start")
        c.startOver()
        return c
    }

    /// No longer on screen: the Mac stops sending it. What was built is kept for a while
    /// (the last few left), unless the Mac closed it.
    func close(_ id: String) {
        guard let c = followed.removeValue(forKey: id) else { return }
        c.flush()
        trace?("close \(id)")
        if c.following == .following {
            kept.append(c)
            if kept.count > keeps { kept.removeFirst(kept.count - keeps) }
        }
        guard let link else { return }
        Task { try? await link.detach(SessionID(unchecked: id)) }
    }

    /// Asks the Mac for its list. One ask at a time: a change that comes while one is out is
    /// answered by asking once more when it returns, so the list shown is never older than the
    /// last change.
    func refresh(_ link: any MacLink) {
        if asking { askAgain = true; return }
        asking = true
        Task {
            var failed = 0
            repeat {
                askAgain = false
                do {
                    let reply = try WireReply(data: try await link.call(try WireRequest.list.data(), timeout: nil))
                    guard case .conversations(let launch, let list) = reply else { throw Unreadable() }
                    self.launch = launch
                    trace?("listed \(list.count)")
                    if conversations != list { conversations = list }
                    listed = true
                    // One the Mac no longer lists was closed there.
                    for (id, c) in followed where !list.contains(where: { $0.id == id }) { c.markGone() }
                    kept.removeAll { c in !list.contains { $0.id == c.id } }
                    problem = nil
                    failed = 0
                } catch {
                    failed += 1
                    problem = error is Unreadable || error is DecodingError
                        ? "This Mac answered in a way this version of Rap can't read."
                        : "Couldn't get the list from this Mac."
                    // A lost connection needs no retry here: the link redials, and signing in
                    // again brings a `sessionsChanged`.
                    if failed <= retries {
                        try? await Task.sleep(for: retryDelay)
                        if connected { askAgain = true }
                    }
                }
            } while askAgain
            asking = false
        }
    }

    private struct Unreadable: Error {}
}
