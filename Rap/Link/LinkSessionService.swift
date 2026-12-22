import Combine
import Foundation
import RapLinkCore
import RapLinkDiscovery
import RapLinkHost
import RapSessionContract

/// A conversation the link can serve, and the project it's in ("claudia › server").
struct HostedConversation {
    let conversation: Conversation
    let project: String
}

/// Rap's conversations as the link sees them (docs/LINK.md): the list, a numbered log of
/// events for each one a device follows, and what a device may ask. The link has already
/// checked that the device is one of the owner's before it calls any of this.
///
/// Nothing is kept for a conversation until a device asks for it. Then its log starts with
/// the transcript as it stands, and each thing that happens is appended as it happens.
@MainActor
final class LinkSessionService: SessionService, AttentionSource {
    nonisolated let contracts = [SessionContract.id]
    nonisolated let changes: AsyncStream<Void>
    private let changed: AsyncStream<Void>.Continuation

    /// New each time the service is made: event numbers start again with it.
    let launch = UUID().uuidString
    /// Entries kept per conversation. A long reply is thousands of deltas; the link's own
    /// default (2,000) is one of those. To be set from what a real session measures.
    static let retention = 20_000
    /// The longest prompt a device may send (the link's frame holds less than 64 KiB).
    static let maxPromptBytes = 32 * 1024

    private let hosted: () -> [HostedConversation]
    private var followed: [UUID: Followed] = [:]
    private var listed: [WireSummary] = []
    private var timer: Timer?

    private final class Followed {
        let conversation: Conversation
        let log: EventLog
        var state: WireState
        /// The requests a device has been told are waiting.
        var requests: [String]
        var watching: [AnyCancellable] = []
        var refreshScheduled = false
        init(conversation: Conversation, log: EventLog) {
            self.conversation = conversation
            self.log = log
            state = conversation.wireState
            requests = conversation.requests.map(\.id)
        }
    }

    init(hosted: @escaping () -> [HostedConversation]) {
        self.hosted = hosted
        (changes, changed) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    }

    /// While the link is on: tells devices when the list changed (a conversation opened or
    /// closed, renamed, working, waiting), and lets go of conversations that closed.
    func start() {
        guard timer == nil else { return }
        listed = summaries()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkList() }
        }
    }

    /// The link is off: nothing is observed or kept.
    func stop() {
        timer?.invalidate()
        timer = nil
        for f in followed.values { f.conversation.linkObserver = nil }
        followed = [:]
    }

    func checkList() {
        let now = summaries()
        if now != listed {
            listed = now
            changed.yield()
        }
        let open = Set(hosted().map(\.conversation.id))
        for (id, f) in followed where !open.contains(id) {
            f.conversation.linkObserver = nil
            followed[id] = nil
        }
    }

    // MARK: Describing

    private func summary(_ h: HostedConversation) -> WireSummary {
        let c = h.conversation
        return WireSummary(id: SessionContract.sessionID(for: c.id), project: h.project,
                           folder: (c.cwd as NSString).lastPathComponent, provider: c.provider.id,
                           agentName: c.provider.agentName, title: c.displayTitle, phase: c.phase.wire, waiting: c.needsInput)
    }

    func summaries() -> [WireSummary] { hosted().map(summary) }

    private func find(_ session: String) throws -> HostedConversation {
        guard let id = SessionContract.conversationID(from: session),
              let h = hosted().first(where: { $0.conversation.id == id }) else {
            throw ProtocolError(.notFound, "no such conversation")
        }
        return h
    }

    private func wire(_ r: Conversation.Request, in c: Conversation) -> WirePermission {
        r.permission.wire(cwd: c.cwd, autoModeOffered: c.autoModeAvailable)
    }

    /// The modes a device may choose: the ones this conversation's own menu offers.
    private func modes(_ c: Conversation) -> [AgentMode] {
        c.provider.capabilities.contains(.modes) ? c.menuModes : []
    }

    private func models(_ c: Conversation) -> [AgentInfo.Model] {
        c.provider.capabilities.contains(.modelSwitch) ? c.models : []
    }

    // MARK: SessionService

    func sessionCount() async -> Int { hosted().count }

    func descriptor(for session: SessionID) async throws -> Data {
        let h = try find(session.rawValue)
        let c = h.conversation
        var d = WireDescriptor(launch: launch, summary: summary(h), state: c.wireState,
                               requests: c.requests.map { wire($0, in: c) },
                               models: models(c).map { WireModel(value: $0.value, name: $0.name) },
                               modes: modes(c).map { WireMode(id: $0.id, name: $0.name, detail: $0.detail) })
        do {
            var data = try d.data()
            if data.count > SessionContract.maxPayloadBytes {
                // It must fit one frame. The requests' details came (or come) as events.
                d.requests = d.requests.map { r in
                    var r = r
                    r.input = nil
                    r.diff = nil
                    return r
                }
                data = try d.data()
            }
            return data
        } catch {
            throw ProtocolError(.internalError, "could not describe the conversation")
        }
    }

    func eventLog(for session: SessionID) async throws -> EventLog {
        let c = try find(session.rawValue).conversation
        if let f = followed[c.id] { return f.log }
        // A history still being read from the agent (a restored Codex conversation) comes first.
        var waited = 0
        while c.historyLoading, waited < 200 {
            try? await Task.sleep(for: .milliseconds(50))
            waited += 1
        }
        if let f = followed[c.id] { return f.log }
        return follow(c, session).log
    }

    func call(_ request: Data, from device: DeviceID) async throws -> Data {
        guard let r = try? WireRequest(data: request) else { throw ProtocolError(.invalid, "malformed request") }
        var reply = WireReply.ok
        switch r {
        case .list:
            var list = summaries()
            // One frame: the first of them, if there are too many to fit.
            while let data = try? WireReply.conversations(launch: launch, list: list).data(),
                  data.count > SessionContract.maxPayloadBytes, !list.isEmpty {
                list.removeLast(max(1, list.count / 4))
            }
            reply = .conversations(launch: launch, list: list)
        case .send(let session, let text):
            let c = try find(session).conversation
            let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !typed.isEmpty else { throw ProtocolError(.invalid, "nothing to send") }
            guard typed.utf8.count <= Self.maxPromptBytes else { throw ProtocolError(.tooLarge, "prompt too long") }
            guard !(c.provider is UnknownProvider) else { throw ProtocolError(.unsupported, "this Rap doesn't know its agent") }
            // Its own turn (queued if one is running). What's typed in the Mac's composer stays there.
            c.post(typed)
        case .interrupt(let session):
            try find(session).conversation.interrupt()
        case .respond(let session, let request, let choice):
            let c = try find(session).conversation
            guard let waiting = c.requests.first(where: { $0.id == request }) else {
                throw ProtocolError(.notFound, "that request is no longer waiting")
            }
            let answers = RemoteAnswer.answers(to: waiting.permission, autoModeOffered: c.autoModeAvailable)
            guard let answer = answers.first(where: { $0.choice.id == choice }) else {
                throw ProtocolError(.invalid, "not one of its choices")
            }
            give(answer, to: waiting, in: c)
        case .setModel(let session, let model):
            let c = try find(session).conversation
            guard models(c).contains(where: { $0.value == model }) else { throw ProtocolError(.invalid, "not one of its models") }
            c.setModel(model)
        case .setMode(let session, let mode):
            let c = try find(session).conversation
            guard modes(c).contains(where: { $0.id == mode }) else { throw ProtocolError(.invalid, "not one of its modes") }
            c.setPermissionMode(mode)
        }
        guard let data = try? reply.data() else { throw ProtocolError(.internalError, "could not encode the reply") }
        return data
    }

    private func give(_ answer: RemoteAnswer, to request: Conversation.Request, in c: Conversation) {
        c.respond(to: request, answer.decision)
        if let mode = answer.mode { c.noteModeChange(mode) }
    }

    // MARK: Following a conversation

    private func follow(_ c: Conversation, _ session: SessionID) -> Followed {
        let f = Followed(conversation: c, log: EventLog(id: session, retention: Self.retention))
        followed[c.id] = f
        for e in c.wireTranscript { append(e, to: f) }
        for r in c.requests { append(WireEvent(.permissionRequested(wire(r, in: c))), to: f) }
        append(WireEvent(.state(f.state)), to: f)
        c.linkObserver = { [weak self, weak f] note in
            guard let self, let f else { return }
            self.heard(note, f)
        }
        // Requests and state are read from what the conversation publishes: they change in
        // many places (answered here, withdrawn, a turn ending, the agent exiting, a rename).
        let refresh: () -> Void = { [weak self, weak f] in
            guard let self, let f else { return }
            self.refreshSoon(f)
        }
        f.watching = [
            c.$requests.sink { _ in refresh() }, c.$phase.sink { _ in refresh() }, c.$title.sink { _ in refresh() },
            c.$model.sink { _ in refresh() }, c.$permissionMode.sink { _ in refresh() },
        ]
        return f
    }

    private func append(_ event: WireEvent, to f: Followed) {
        guard let payloads = try? event.payloads() else { return }
        for p in payloads { f.log.append(p) }
    }

    private func heard(_ note: Conversation.LinkNote, _ f: Followed) {
        switch note {
        case .update(let u):
            switch u {
            case .notice, .warning, .error:
                break  // written into the transcript next: it comes as that line
            default:
                append(WireEvent(.update(u.wire)), to: f)
            }
        case .line(let kind, let text):
            switch kind {
            case .notice: append(WireEvent(.update(.notice(text))), to: f)
            case .warning: append(WireEvent(.update(.warning(text))), to: f)
            case .error: append(WireEvent(.update(.error(text))), to: f)
            default: break
            }
        case .prompt(let id, let text, let images, let queued):
            append(WireEvent(.prompt(WirePrompt(id: id, text: text, imageCount: images, queued: queued))), to: f)
        case .promptsWithdrawn(let ids):
            append(WireEvent(.promptsWithdrawn(ids: ids)), to: f)
        }
        refreshSoon(f)
    }

    /// On the next turn of the run loop, when what was published has been set.
    private func refreshSoon(_ f: Followed) {
        guard !f.refreshScheduled else { return }
        f.refreshScheduled = true
        DispatchQueue.main.async { [weak self, weak f] in
            guard let self, let f else { return }
            f.refreshScheduled = false
            self.refresh(f)
        }
    }

    private func refresh(_ f: Followed) {
        let c = f.conversation
        guard followed[c.id] === f else { return }
        let waiting = c.requests
        let ids = waiting.map(\.id)
        for id in f.requests where !ids.contains(id) { append(WireEvent(.permissionCancelled(id: id)), to: f) }
        for r in waiting where !f.requests.contains(r.id) { append(WireEvent(.permissionRequested(wire(r, in: c))), to: f) }
        f.requests = ids
        let state = c.wireState
        if state != f.state {
            f.state = state
            append(WireEvent(.state(state)), to: f)
        }
        checkList()
    }

    // MARK: AttentionSource

    /// A conversation's first request a device can answer, with the labels it's offered by.
    private func attention(_ c: Conversation) -> (request: Conversation.Request, answers: [(label: String, answer: RemoteAnswer)])? {
        for r in c.requests {
            let answers = RemoteAnswer.answers(to: r.permission, autoModeOffered: c.autoModeAvailable)
            guard !answers.isEmpty else { continue }
            // Told apart by label: two alike get a number.
            var seen: [String: Int] = [:]
            let labelled = answers.map { a -> (label: String, answer: RemoteAnswer) in
                seen[a.choice.label, default: 0] += 1
                let n = seen[a.choice.label]!
                return (n == 1 ? a.choice.label : "\(a.choice.label) (\(n))", a)
            }
            return (r, labelled)
        }
        return nil
    }

    /// The conversations waiting on an answer a device can give.
    func blocked() async -> [AttentionHost.Blocked] {
        hosted().compactMap { h in
            let c = h.conversation
            guard let a = attention(c) else { return nil }
            let p = wire(a.request, in: c)
            let what = [p.title, p.summary].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
            return AttentionHost.Blocked(sessionID: SessionID(unchecked: SessionContract.sessionID(for: c.id)), title: c.displayTitle,
                                         program: c.provider.agentName, message: what.isEmpty ? "Needs your decision" : what,
                                         choices: a.answers.map(\.label))
        }
    }

    func answer(_ session: SessionID, _ choice: String) async throws {
        let c = try find(session.rawValue).conversation
        guard let a = attention(c), let picked = a.answers.first(where: { $0.label == choice }) else {
            throw ProtocolError(.notFound, "that request is no longer waiting")
        }
        give(picked.answer, to: a.request, in: c)
    }
}
