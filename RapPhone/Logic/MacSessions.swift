import Foundation
import Observation
import RapLinkCore
import RapSessionContract

/// What the phone's logic needs of a connection to a Mac. `HostConnection` is one; so is the
/// client `LoopbackLink` gives a test.
nonisolated protocol MacLink: Sendable {
    func call(_ request: Data, timeout: Duration?) async throws -> Data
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
        switch update {
        case .state(let s):
            connected = s == .connected
        case .sessionsChanged:
            connected = true
            if let link { refresh(link) }
        default:
            break
        }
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
                    if conversations != list { conversations = list }
                    listed = true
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
