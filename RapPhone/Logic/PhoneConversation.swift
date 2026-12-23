import Foundation
import Observation
import RapLinkCore
import RapSessionContract

/// A conversation on a Mac as the phone follows it: the transcript built from the Mac's events
/// by the Mac's own `Transcript`, how the conversation stands, the requests waiting, and what
/// the phone may ask of it. Made and fed by `MacSessions`.
///
/// The link's rules for a client live here (docs/LINK.md, docs/IPHONE-MILESTONE-1.md):
/// - it's attached from the log's first event when opened: the transcript is in memory, so a
///   resume point from an earlier run of the app is no use to it;
/// - an attach that replays from the first event is a new start, whatever was held (the Mac
///   app started again, or this asked): what was built is thrown away;
/// - an attach that doesn't continue what's held (another `launch`, a truncated replay,
///   numbers that don't follow) and a gap the link reports can't be mended: start over;
/// - an event it can't read is skipped, not fatal.
@Observable final class PhoneConversation: Identifiable {
    enum Following: Equatable {
        /// Asked for; nothing has come yet.
        case opening
        case following
        /// The Mac no longer has it (closed there).
        case gone
        case failed(String)
    }

    let id: String
    private(set) var following: Following = .opening
    /// Replaced, not emptied, when the conversation starts over.
    private(set) var transcript = Transcript()

    // How it stands, from the attach's descriptor and each `state` since.
    private(set) var summary: WireSummary?
    private(set) var phase: WirePhase = .idle
    private(set) var title = ""
    private(set) var model: String?
    /// What the Mac's model menu reads ("Default · High"); nil from a Mac that doesn't say.
    private(set) var modelLabel: String?
    private(set) var mode = ""
    private(set) var models: [WireModel] = []
    private(set) var modes: [WireMode] = []
    /// When the running turn started; nil when none runs (or the Mac is too old to say).
    private(set) var turnStarted: Date?
    /// The conversation's folder on the Mac: a tool's files are shown relative to it.
    private(set) var cwd = ""
    /// Requests waiting, oldest first. One with no choices can only be answered on the Mac.
    private(set) var requests: [WirePermission] = []
    /// A transient line ("Compacting conversation…").
    private(set) var status: String?
    private(set) var backgroundTasks: [WireTask] = []

    /// The log no longer has its beginning (a very long session): the transcript starts partway.
    private(set) var incomplete = false
    /// Why the last thing asked of the Mac wasn't done; nil once something is.
    private(set) var refusal: String?
    /// Events that couldn't be read (a newer Mac's), and times it started over. For tests and logs.
    private(set) var skipped = 0
    private(set) var startedOver = 0

    @ObservationIgnored private weak var mac: MacSessions?
    @ObservationIgnored private var launch: String?
    @ObservationIgnored private var lastSeq: UInt64?
    /// Asked to attach from the first event; its answer hasn't come.
    @ObservationIgnored private var askedFromStart = false
    @ObservationIgnored private var unsent = false
    /// Events that arrived and aren't applied yet (`took`), and how long they're gathered for.
    @ObservationIgnored private var pending: [SessionEvent] = []
    @ObservationIgnored private var flushing: Task<Void, Never>?
    @ObservationIgnored var batch: Duration = .milliseconds(30)
    @ObservationIgnored private var assembler = WireEventAssembler()
    @ObservationIgnored private var prompts: [String: ConversationItem] = [:]

    private var session: SessionID { SessionID(unchecked: id) }

    init(id: String, summary: WireSummary?, mac: MacSessions) {
        self.id = id
        self.summary = summary
        self.mac = mac
        title = summary?.title ?? ""
        phase = summary?.phase ?? .idle
    }

    // MARK: Attaching

    /// Follows from the log's first event, throwing away anything built.
    func startOver() {
        if lastSeq != nil || launch != nil { startedOver += 1 }
        reset()
        askedFromStart = true
        guard let link = mac?.link else { unsent = true; return }   // asked when the Mac is reached
        unsent = false
        let session = session
        Task {
            do {
                try await link.attach(session, afterSeq: 0)
            } catch let e as ProtocolError where e.code == .notFound {
                following = .gone
            } catch {
                // The link keeps the attach and makes it again when it reconnects.
                if following == .opening { following = .failed("Couldn't open this conversation. Trying again when the Mac is reachable.") }
            }
        }
    }

    /// Opened again after being left (MacSessions keeps a few): follows on from the last event
    /// held, so what's built is shown at once and only what was missed is sent. The Mac's
    /// answer decides (`took`): anything but a plain continuation starts over.
    func resume() {
        flush()
        guard let lastSeq, launch != nil, following == .following, let link = mac?.link else { startOver(); return }
        askedFromStart = false
        unsent = false
        let session = session
        Task {
            do {
                try await link.attach(session, afterSeq: lastSeq)
            } catch let e as ProtocolError where e.code == .notFound {
                following = .gone
            } catch {
                // The link keeps the attach and makes it again when it reconnects.
            }
        }
    }

    /// Signed in to the Mac: an ask made while there was no connection is made now. (One that
    /// was sent and lost is the link's to make again; it keeps the attach.)
    func connected() {
        if unsent { startOver() }
    }

    func markGone() {
        flush()
        following = .gone
    }

    /// The link couldn't deliver some events. They can't be fetched, so the conversation is read
    /// again from the start. Not while that is already being asked for: a log that has lost
    /// its beginning answers with a gap for it (before the attach's own answer, which says
    /// `truncated`), and asking again would get the same.
    func gap() {
        flush()
        if askedFromStart { return }
        startOver()
    }

    private func reset() {
        flushing?.cancel()
        flushing = nil
        pending = []
        transcript = Transcript()
        assembler = WireEventAssembler()
        prompts = [:]
        requests = []
        status = nil
        backgroundTasks = []
        lastSeq = nil
        launch = nil
        incomplete = false
    }

    /// The Mac's answer to an attach: this one's own, or the link's when it reconnected.
    func took(_ r: AttachResult) {
        flush()
        guard let d = try? WireDescriptor(data: r.descriptor) else {
            following = .failed("This Mac describes the conversation in a way this version of Rap can't read.")
            return
        }
        let continues = launch == d.launch && !r.truncated && lastSeq.map { r.replayFrom == $0 + 1 } == true
        if r.replayFrom <= 1 || (askedFromStart && r.truncated) {
            // From the log's start (or as near as it still goes): a new start.
            if lastSeq != nil { startedOver += 1 }
            reset()
            incomplete = r.replayFrom > 1
            askedFromStart = false
        } else if continues {
            askedFromStart = false
        } else if askedFromStart {
            return   // an attachment being replaced; this one's answer is still to come
        } else {
            startOver()
            return
        }
        mac?.trace?("following \(id): \(transcript.items.count) items held, \(d.requests.count) waiting")
        launch = d.launch
        following = .following
        summary = d.summary
        cwd = d.cwd ?? ""
        take(d.state)
        models = d.models
        modes = d.modes
        // Those waiting now; what's already held of one (its details came as an event) is kept.
        requests = d.requests.map { now in requests.first { $0.id == now.id } ?? now }
    }

    // MARK: Events

    /// An event from the Mac. Taken in batches, a moment apart: a replay sends thousands
    /// one after another, and applying each as it came meant a redraw of the transcript for
    /// each (measured 2026-12-23: 2,000 events in 43 s). Together they're one change to
    /// draw. Live, the wait is too short to see.
    func took(_ e: SessionEvent) {
        pending.append(e)
        guard flushing == nil else { return }
        let wait = batch
        flushing = Task { [weak self] in
            try? await Task.sleep(for: wait)
            self?.flush()
        }
    }

    /// Applies what's waiting, in order. Before anything else is taken (an attach's answer,
    /// a gap, leaving and coming back), so the order things arrived in is the order kept.
    func flush() {
        flushing?.cancel()
        flushing = nil
        guard !pending.isEmpty else { return }
        let batch = pending
        pending = []
        for e in batch { apply(e) }
    }

    private func apply(_ e: SessionEvent) {
        lastSeq = e.seq
        if e.seq % 2000 == 0 { mac?.trace?("event #\(e.seq) of \(id), \(transcript.items.count) items") }
        let event: WireEvent?
        do { event = try assembler.take(e.payload) } catch {
            skipped += 1
            assembler = WireEventAssembler()
            return
        }
        guard let event else { return }   // a part of a large event; more are due
        let before = transcript.items.count
        switch event.kind {
        case .update(let u): take(u, at: event.date)
        case .prompt(let p):
            prompts[p.id] = transcript.addPrompt(p.text, queuedAs: p.queued ? p.id : nil)
        case .promptsWithdrawn(let ids):
            // Stopped before the agent started: back in the Mac's composer.
            let gone = ids.compactMap { prompts.removeValue(forKey: $0) }
            transcript.items.removeAll { item in gone.contains { $0 === item } }
        case .permissionRequested(let p):
            mac?.trace?("request \(id) #\(e.seq), \(transcript.items.count) items")
            if let i = requests.firstIndex(where: { $0.id == p.id }) { requests[i] = p } else { requests.append(p) }
        case .permissionCancelled(let id):
            requests.removeAll { $0.id == id }
        case .state(let s):
            take(s)
        case .part:
            break   // the assembler's
        }
        // What was written at another time than now (a transcript replayed) says when.
        if let date = event.date, transcript.items.count > before {
            for item in transcript.items[before...] { item.date = Date(timeIntervalSince1970: date) }
        }
    }

    private func take(_ s: WireState) {
        phase = s.phase
        title = s.title
        model = s.model
        modelLabel = s.modelLabel
        mode = s.mode
        turnStarted = s.turnStarted.map { Date(timeIntervalSince1970: $0) }
        if let m = s.models { models = m }
        if let m = s.modes { modes = m }
        // Nothing waits in a queue when no turn runs (an interrupt cancels queued prompts).
        if s.phase == .idle { transcript.unqueueAll() }
    }

    private func take(_ u: WireUpdate, at date: Double?) {
        switch u {
        case .turnEnded(_, let seconds):
            // (Why it failed, if it did, comes as its own line.)
            transcript.finishStreaming()
            status = nil
            transcript.markTurnEnd(at: date.map { Date(timeIntervalSince1970: $0) }, duration: seconds)
            // The next turn (a queued prompt's) counts from nothing, as the Mac's does.
            transcript.activity.reset()
        case .userPrompt(let text, _):
            transcript.addPrompt(text)
        case .promptTakenUp(let id):
            transcript.tookUp(id)
        case .notice(let t): transcript.append(.notice, t)
        case .warning(let t): transcript.append(.warning, t)
        case .error(let t): transcript.append(.error, t)
        case .status(let s): status = s
        case .backgroundTasks(let tasks): backgroundTasks = tasks
        case .session, .title, .mode, .activity, .commands, .suggestion:
            break   // `state` says how the conversation stands; the rest isn't shown yet
        default:
            transcript.apply(AgentUpdate(wire: u))
        }
    }

    // MARK: What the phone asks

    /// A prompt, as its own turn on the Mac (queued there if one is running). It appears in the
    /// transcript when the Mac says it was posted.
    func send(_ text: String) async -> Bool { await ask(.send(session: id, text: text)) }
    func interrupt() async -> Bool { await ask(.interrupt(session: id)) }
    func respond(to request: String, choice: String) async -> Bool { await ask(.respond(session: id, request: request, choice: choice)) }
    func setModel(_ model: String) async -> Bool { await ask(.setModel(session: id, model: model)) }
    func setMode(_ mode: String) async -> Bool { await ask(.setMode(session: id, mode: mode)) }

    private func ask(_ request: WireRequest) async -> Bool {
        guard let link = mac?.link else { refusal = "The Mac can't be reached."; return false }
        do {
            guard try WireReply(data: try await link.call(try request.data(), timeout: nil)) == .ok else { throw Unexpected() }
            refusal = nil
            return true
        } catch let e as ProtocolError {
            refusal = e.message
        } catch {
            refusal = "The Mac didn't answer."
        }
        return false
    }

    private struct Unexpected: Error {}
}
