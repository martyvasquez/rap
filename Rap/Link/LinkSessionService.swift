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
    /// The project as a request's card names it ("rap"): `project` for a worktree is "claudia › server".
    var projectName: String?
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
    /// Entries kept per conversation. What streams is joined before it's an entry (`heard`),
    /// so a turn is a few entries for each second it streams and one for each settled thing.
    static let retention = 20_000
    /// (Settable so a test can make a log lose its beginning.)
    private let retention: Int
    /// Streamed text waits this long, or until it's this large, to be one entry; a tool's
    /// input as it's written is only a count (the settled `tool` has the input), and waits
    /// longer. Anything else that happens in the conversation sends what's waiting first.
    static let textDelay: Duration = .milliseconds(250)
    static let inputDelay: Duration = .seconds(1)
    static let maxDeltaBytes = 1024
    /// The longest prompt a device may send (the link's frame holds less than 64 KiB).
    static let maxPromptBytes = 32 * 1024

    private let hosted: () -> [HostedConversation]
    private let textDelay: Duration
    private let inputDelay: Duration
    private var followed: [UUID: Followed] = [:]
    private var listed: [WireSummary] = []
    private var timer: Timer?

    private final class Followed {
        let conversation: Conversation
        let log: EventLog
        /// What a device was last told: how it stands, and the models and modes it may choose.
        var state: WireState
        var models: [WireModel]
        var modes: [WireMode]
        /// The requests a device has been told are waiting.
        var requests: [String]
        var watching: [AnyCancellable] = []
        var refreshScheduled = false
        /// Streamed pieces not yet an entry.
        var pending: Pending?
        var flushScheduled = false
        init(conversation: Conversation, log: EventLog) {
            self.conversation = conversation
            self.log = log
            state = conversation.wireState
            models = conversation.wireModels
            modes = conversation.wireModes
            requests = conversation.requests.map(\.id)
        }
    }

    private enum Pending {
        case text(block: String, text: String)
        case input(characters: Int)
    }

    init(hosted: @escaping () -> [HostedConversation], textDelay: Duration = LinkSessionService.textDelay,
         inputDelay: Duration = LinkSessionService.inputDelay, retention: Int = LinkSessionService.retention) {
        self.hosted = hosted
        self.retention = retention
        self.textDelay = textDelay
        self.inputDelay = inputDelay
        (changes, changed) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    }

    /// Called when what `blocked()` returns may have changed: a hosted conversation's request
    /// arrived, was answered on the Mac, or was cancelled. The link then publishes or
    /// withdraws the notification at once (rap-link 0.7.0, `LinkHost.attentionChanged`),
    /// where it otherwise waits for its next look, up to 3 s. Set by LinkController.
    var attentionChanged: (() -> Void)?
    private var requestsObserver: (any NSObjectProtocol)?

    /// While the link is on: tells devices when the list changed (a conversation opened or
    /// closed, renamed, working, waiting), and lets go of conversations that closed.
    func start() {
        guard timer == nil else { return }
        listed = summaries()
        requestsObserver = NotificationCenter.default.addObserver(forName: Conversation.requestsChanged, object: nil, queue: nil) { [weak self] note in
            let changed = ObjectIdentifier(note.object as AnyObject)
            MainActor.assumeIsolated {
                guard let self, self.hosted().contains(where: { ObjectIdentifier($0.conversation) == changed }) else { return }
                self.attentionChanged?()
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkList() }
        }
    }

    /// The link is off: nothing is observed or kept.
    func stop() {
        timer?.invalidate()
        timer = nil
        if let requestsObserver { NotificationCenter.default.removeObserver(requestsObserver) }
        requestsObserver = nil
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
        r.permission.wire(cwd: c.cwd, autoModeOffered: c.autoModeAvailable, projectName: projectName(c))
    }

    /// What a device may answer to a request, worded as its card on the Mac is.
    private func answers(to r: Conversation.Request, in c: Conversation) -> [RemoteAnswer] {
        RemoteAnswer.answers(to: r.permission, autoModeOffered: c.autoModeAvailable, projectName: projectName(c))
    }

    private func projectName(_ c: Conversation) -> String {
        let h = hosted().first { $0.conversation === c }
        return h?.projectName ?? h?.project ?? (c.cwd as NSString).lastPathComponent
    }

    // MARK: SessionService

    func sessionCount() async -> Int { hosted().count }

    func descriptor(for session: SessionID) async throws -> Data {
        let h = try find(session.rawValue)
        let c = h.conversation
        var d = WireDescriptor(launch: launch, summary: summary(h), state: c.wireState,
                               requests: c.requests.map { wire($0, in: c) },
                               models: c.wireModels, modes: c.wireModes, cwd: c.cwd)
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
            let answers = answers(to: waiting, in: c)
            guard let answer = answers.first(where: { $0.choice.id == choice }) else {
                throw ProtocolError(.invalid, "not one of its choices")
            }
            give(answer, to: waiting, in: c)
        case .setModel(let session, let model):
            let c = try find(session).conversation
            guard c.wireModels.contains(where: { $0.value == model }) else { throw ProtocolError(.invalid, "not one of its models") }
            c.setModel(model)
        case .setMode(let session, let mode):
            let c = try find(session).conversation
            guard c.wireModes.contains(where: { $0.id == mode }) else { throw ProtocolError(.invalid, "not one of its modes") }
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
        let f = Followed(conversation: c, log: EventLog(id: session, retention: retention))
        followed[c.id] = f
        for e in c.wireTranscript { append(e, to: f) }
        for r in c.requests { append(WireEvent(.permissionRequested(wire(r, in: c))), to: f) }
        var state = f.state
        state.models = f.models
        state.modes = f.modes
        append(WireEvent(.state(state)), to: f)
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
            c.$models.sink { _ in refresh() }, c.$offeredModes.sink { _ in refresh() },
        ]
        return f
    }

    /// An entry (or, for a large event, its parts), after any streamed pieces that came before it.
    private func append(_ event: WireEvent, to f: Followed) {
        flush(f)
        write(event, to: f)
    }

    private func write(_ event: WireEvent, to f: Followed) {
        guard let payloads = try? event.payloads() else { return }
        for p in payloads { f.log.append(p) }
    }

    /// A streamed piece: joined to the ones waiting if it continues them. An agent sends a
    /// reply a few characters at a time, and a tool's input likewise (a 58 KB Write was
    /// 11,570 pieces): one entry each would fill the log in two large writes.
    private func stream(_ piece: Pending, _ f: Followed) {
        switch (f.pending, piece) {
        case (.text(let block, let sofar)?, .text(let id, let more)) where block == id:
            f.pending = .text(block: block, text: sofar + more)
        case (.input(let sofar)?, .input(let more)):
            f.pending = .input(characters: sofar + more)
        default:
            flush(f)
            f.pending = piece
        }
        if case .text(_, let text)? = f.pending, text.utf8.count >= Self.maxDeltaBytes {
            flush(f)
            return
        }
        guard !f.flushScheduled else { return }
        f.flushScheduled = true
        let delay = if case .input = piece { inputDelay } else { textDelay }
        Task { [weak self, weak f] in
            try? await Task.sleep(for: delay)
            guard let self, let f else { return }
            f.flushScheduled = false
            self.flush(f)
        }
    }

    private func flush(_ f: Followed) {
        guard let pending = f.pending else { return }
        f.pending = nil
        switch pending {
        case .text(let block, let text): write(WireEvent(.update(.blockDelta(id: block, text: text))), to: f)
        case .input(let n): write(WireEvent(.update(.inputDelta(characters: n))), to: f)
        }
    }

    private func heard(_ note: Conversation.LinkNote, _ f: Followed) {
        switch note {
        case .update(let u):
            switch u {
            case .notice, .warning, .error:
                break  // written into the transcript next: it comes as that line
            case .blockDelta(let id, let text):
                stream(.text(block: id, text: text), f)
                return
            case .inputDelta(let n):
                stream(.input(characters: n), f)
                return
            case .activity where f.conversation.turnRunning:
                // Claude Code's comes with every piece it streams, and says something only
                // when no turn is running (one Rap didn't start): this is heard before it's applied.
                return
            case .turnEnded(let error):
                // With the turn's time, as the Mac will mark it (heard before it's applied).
                // And with when it ended, which is the time that shows.
                append(WireEvent(.update(.turnEnded(error: error, seconds: f.conversation.turnSeconds)),
                                 date: Date().timeIntervalSince1970), to: f)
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
        // The lists go with the state, each only when it changed.
        var state = c.wireState
        let models = c.wireModels, modes = c.wireModes
        if state != f.state || models != f.models || modes != f.modes {
            f.state = state
            if models != f.models { f.models = models; state.models = models }
            if modes != f.modes { f.modes = modes; state.modes = modes }
            append(WireEvent(.state(state)), to: f)
        }
        checkList()
    }

    // MARK: AttentionSource

    private typealias Answerable = (request: Conversation.Request, answers: [(label: String, answer: RemoteAnswer)])

    /// A conversation's requests a device can answer, in order, each with the labels it's offered by.
    private func answerable(_ c: Conversation) -> [Answerable] {
        c.requests.compactMap { r in
            let answers = answers(to: r, in: c)
            guard !answers.isEmpty else { return nil }
            // Told apart by label: two alike get a number.
            var seen: [String: Int] = [:]
            let labelled = answers.map { a -> (label: String, answer: RemoteAnswer) in
                seen[a.choice.label, default: 0] += 1
                let n = seen[a.choice.label]!
                return (n == 1 ? a.choice.label : "\(a.choice.label) (\(n))", a)
            }
            return (r, labelled)
        }
    }

    /// Every request waiting on an answer a device can give: a notification each (rap-link
    /// 0.2.0; before, a conversation's first).
    func blocked() async -> [AttentionHost.Blocked] {
        hosted().flatMap { h -> [AttentionHost.Blocked] in
            let c = h.conversation
            return answerable(c).map { a in
                let p = wire(a.request, in: c)
                let what = [p.title, p.summary].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
                return AttentionHost.Blocked(sessionID: SessionID(unchecked: SessionContract.sessionID(for: c.id)), request: a.request.id,
                                             title: c.displayTitle, program: c.provider.agentName,
                                             message: what.isEmpty ? "Needs your decision" : what, choices: a.answers.map(\.label))
            }
        }
    }

    /// An answer that names no request: the conversation's first.
    func answer(_ session: SessionID, _ choice: String) async throws {
        try await answer(session, request: nil, choice)
    }

    func answer(_ session: SessionID, request: String?, _ choice: String) async throws {
        let c = try find(session.rawValue).conversation
        let waiting = answerable(c)
        // A request that's named and gone is not answered by way of another.
        let asked = if let request { waiting.first { $0.request.id == request } } else { waiting.first }
        guard let a = asked, let picked = a.answers.first(where: { $0.label == choice }) else {
            throw ProtocolError(.notFound, "that request is no longer waiting")
        }
        give(picked.answer, to: a.request, in: c)
    }
}
