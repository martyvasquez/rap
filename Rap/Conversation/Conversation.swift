import AppKit
import Combine

/// A conversation tab: the transcript, the agent, and what it's waiting on.
/// It shows what Claude Code reports and passes on what the user types or
/// decides; it never steers the agent itself.
final class Conversation: ObservableObject, Identifiable {
    enum Phase: Equatable {
        case idle
        /// The agent is starting (nothing sent yet).
        case starting
        case working
    }

    /// A permission prompt or question, and when it came in.
    struct Request: Identifiable {
        let permission: PermissionRequest
        let received = Date()
        var id: String { permission.id }
    }

    struct BackgroundTask: Identifiable, Equatable {
        let id: String
        let description: String
    }

    typealias SessionFactory = @MainActor (_ cwd: String, _ launch: AgentLaunch) async throws -> AgentSession

    /// Where a fork came from, until its own session exists.
    struct ForkSource: Equatable {
        var sessionID: String
        var entryUUID: String
        var title: String
    }

    let id: UUID
    let cwd: String
    /// The agent it runs on (docs/PROVIDERS.md); one per conversation.
    let provider: Provider

    /// The transcript (Rap/Transcript/Transcript.swift, shared with the phone app). Its items
    /// are read and published here as the conversation's own.
    let transcript = Transcript()
    private var transcriptChanges: AnyCancellable?
    internal(set) var items: [ConversationItem] {
        get { transcript.items }
        set { transcript.items = newValue }
        _modify { yield &transcript.items }
    }
    @Published internal(set) var phase: Phase = .idle
    @Published internal(set) var requests: [Request] = [] {
        // Which requests wait changed (one arrived, was answered or cancelled): the link tells
        // a device that's away at once (LinkSessionService), not at its next look.
        didSet {
            if requests.map(\.id) != oldValue.map(\.id) { NotificationCenter.default.post(name: Self.requestsChanged, object: self) }
        }
    }
    static let requestsChanged = Notification.Name("Conversation.requestsChanged")
    @Published internal(set) var sessionID: String?
    /// The model in use (Claude Code's id for it).
    @Published internal(set) var model: String?
    @Published internal(set) var models: [AgentInfo.Model] = []
    @Published internal(set) var commands: [AgentInfo.Command] = []
    @Published internal(set) var permissionMode = "default"
    /// Modes offered only once the session shows they work (Claude's auto:
    /// the user's default, or Claude Code switched to it), as the CLI does.
    @Published internal(set) var offeredModes: Set<String> = []
    var autoModeAvailable: Bool { offeredModes.contains("auto") }
    /// A transient status line ("Compacting conversation…", "Retrying…").
    @Published internal(set) var status: String?
    /// Claude Code's name for the session (/rename, or its own).
    @Published internal(set) var title: String?
    @Published internal(set) var backgroundTasks: [BackgroundTask] = []
    /// How full the context window is, 0–100.
    @Published internal(set) var contextPercent: Double?
    @Published internal(set) var turnStarted: Date?
    /// The history is being read from the agent (a restored Codex conversation).
    @Published internal(set) var historyLoading = false
    /// Claude Code's guess at the next prompt (its prompt suggestions), shown
    /// in the empty composer in place of the placeholder; Tab takes it.
    @Published internal(set) var suggestion: String?

    /// Remote Control (as /remote-control in the CLI): continue this
    /// conversation from claude.ai or the Claude app.
    enum RemoteControl: Equatable {
        case off
        case connecting
        /// The session's link on claude.ai.
        case on(URL?)
        case failed(String)
    }

    @Published internal(set) var remoteControl: RemoteControl = .off
    /// False when Claude Code says Remote Control can't work here (an
    /// organization's policy, a login that isn't a claude.ai account).
    @Published internal(set) var remoteControlAvailable = true
    /// What was last chosen in this tab: it outlasts Claude Code restarting.
    /// Until then the user's Claude Code settings decide, as in the CLI.
    internal var remoteControlChoice: Bool?
    private var remoteControlAutoEnable = false
    private var remoteControlWanted: Bool { remoteControlChoice ?? remoteControlAutoEnable }

    // The composer
    @Published var draft = ""
    @Published var attachments: [NSImage] = []
    /// Passages of the transcript quoted in the next prompt (Quotes.swift).
    @Published var quotes: [Quote] = []
    /// A quote just added: its card opens and its comment takes the keyboard.
    @Published var quoteToComment: UUID?
    /// Bumped to put the keyboard in the composer.
    @Published var composerFocus = 0
    /// An item to scroll into view (a quote's source).
    @Published var revealItemID: String?

    var activity: TurnActivity { transcript.activity }

    /// What a device following this conversation over the link hears, as it
    /// happens (Rap/Link/LinkSessionService.swift). Nil, as it is unless the
    /// link is on and a device asked: nothing is done for it.
    enum LinkNote {
        /// What the agent reported, before it's applied.
        case update(AgentUpdate)
        /// A line Rap wrote into the transcript.
        case line(ConversationItem.Kind, String)
        /// A prompt posted (here or by a device); `id` is what the agent takes up.
        case prompt(id: String, text: String, images: Int, queued: Bool)
        case promptsWithdrawn([String])
    }
    var linkObserver: ((LinkNote) -> Void)?

    /// What the notifications dropdown hears about (Activity.swift): a turn
    /// finished or failed, or Claude asked something. Not for a turn you
    /// stopped, or the tab closing.
    enum Alert: Equatable { case done, error, attention }
    let alerts = PassthroughSubject<Alert, Never>()

    /// A fork not yet started: its first prompt starts it from here.
    @Published internal(set) var forkSource: ForkSource?
    /// Another agent's conversation carried over (P4), sent ahead of the
    /// first prompt; nil once sent.
    internal(set) var handoff: Handoff?

    /// The model chosen in this tab's menu; survives restarts and relaunch.
    internal(set) var pickedModel: String?
    /// The reasoning effort chosen in this tab (nil: the model's default); saved with it.
    @Published internal(set) var effort: String?
    /// The effort the agent says is in effect (Claude Code's comes from its settings).
    @Published internal(set) var agentEffort: String?

    private let makeSession: SessionFactory
    internal var session: AgentSession?
    /// From asking for the agent until it takes messages.
    internal var launching = false
    /// Messages waiting for the agent to start: prompts as (text, images, uuid).
    internal var pendingPrompts: [(text: String, images: [AgentImage], uuid: String, item: ConversationItem)] = []
    private var pendingMode: String?
    private var stopping = false

    /// A name waiting to be sent to the agent when it's idle.
    internal var pendingName: String?

    // Turn bookkeeping (see ConversationUpdates.swift)
    /// Prompts Claude Code hasn't taken up yet (it queues them while busy).
    internal var waitingPrompts: Set<String> = []
    internal var queuedItems: [String: ConversationItem] { transcript.queuedItems }
    internal var turnRunning = false
    internal var turnPrompt: String?
    internal var interrupted = false
    internal var resultCount = 0
    /// Blocks streaming in, and lines updated in place: the transcript's (for the link's
    /// account of it, Rap/Link/TranscriptEvents.swift).
    internal var streaming: [String: ConversationItem] { transcript.streaming }
    internal var informational: [String: ConversationItem] { transcript.informational }

    init(id: UUID = UUID(), cwd: String, sessionID: String? = nil, pickedModel: String? = nil, effort: String? = nil, title: String? = nil,
         forkSource: ForkSource? = nil, handoff: Handoff? = nil, carried: [ConversationItem] = [], mode: String? = nil,
         provider: Provider = Providers.claude, makeSession: SessionFactory? = nil) {
        self.id = id
        self.cwd = cwd
        self.provider = provider
        self.sessionID = sessionID
        self.pickedModel = pickedModel
        self.effort = effort
        self.title = title
        self.makeSession = makeSession ?? { cwd, launch in try await provider.makeSession(cwd: cwd, launch: launch) }
        // Whoever observes the conversation hears of its transcript's items as before.
        transcriptChanges = transcript.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        models = ModelCatalog.models(provider.id)
        // Until the agent says, the mode it will start in, from its own settings.
        if let d = provider.defaultMode(cwd: cwd) {
            permissionMode = d.mode
            noteOffered(d.mode)
        }
        // A mode chosen in this tab before (restored): back in force when it starts.
        if let mode, provider.modes.contains(where: { $0.id == mode }) {
            noteOffered(mode)
            setPermissionMode(mode)
        }
        if let handoff {
            // Carried over from another agent: its conversation greyed, then the line.
            self.handoff = handoff
            items = carried.map { $0.carriedCopy() }
            append(.notice, Handoff.notice(handoff.source))
        } else if provider is UnknownProvider {
            append(.notice, "This conversation is with “\(provider.id)”, which this version of Rap doesn’t know. Update Rap to see and continue it.")
        } else if let sessionID {
            loadHistory(sessionID)
        } else if let forkSource {
            self.forkSource = forkSource
            loadHistory(forkSource.sessionID, upTo: forkSource.entryUUID, takeTitle: false)
            append(.notice, "Forked from “\(forkSource.title)” · the next prompt continues from here")
        }
    }

    /// The permission modes in the menu: the provider's, less those not offered yet.
    var menuModes: [AgentMode] {
        provider.modes.filter { !$0.whenOffered || offeredModes.contains($0.id) }
    }

    /// A mode as the menu names it (an unknown one by its id).
    func mode(_ id: String) -> AgentMode {
        provider.modes.first { $0.id == id } ?? AgentMode(id: id, name: id, detail: "")
    }

    private func noteOffered(_ mode: String) {
        if provider.modes.contains(where: { $0.id == mode && $0.whenOffered }) { offeredModes.insert(mode) }
    }

    /// How the agent starts: resumed, or (a fork not started yet) forked.
    var launch: AgentLaunch {
        if let sessionID { return AgentLaunch(resume: sessionID) }
        if let forkSource { return AgentLaunch(resume: forkSource.sessionID, forkAt: forkSource.entryUUID) }
        return AgentLaunch()
    }

    var isReady: Bool { session?.isRunning == true && !launching }
    var needsInput: Bool { !requests.isEmpty }

    /// The model's name for the menu ("Opus 5.5").
    var modelName: String? {
        guard let model else { return models.isEmpty ? nil : "Default" }
        return models.first { $0.value == model }?.name ?? Self.prettyModel(model)
    }

    /// What the model menu reads: the model and, where the agent has one, its effort
    /// ("Opus 5.5 · High"; "Default · High" before the agent says which model it's on).
    var modelLabel: String {
        let model = modelName ?? provider.agentName
        guard provider.capabilities.contains(.effort), let e = effectiveEffort,
              currentModel?.efforts.isEmpty == false else { return model }
        return "\(model) · \(Self.effortLabel(e))"
    }

    /// An effort as the menus name it ("High", "Extra high").
    static func effortLabel(_ e: String) -> String {
        switch e {
        case "xhigh": "Extra high"
        default: e.prefix(1).uppercased() + e.dropFirst()
        }
    }

    /// What the tab is called: Claude Code's name, else the first prompt.
    var displayTitle: String {
        if let title, !title.isEmpty { return title }
        if let first = items.first(where: { $0.kind == .user && !$0.text.isEmpty })?.text {
            return String(first.split(separator: "\n").first ?? "").prefix(40).trimmingCharacters(in: .whitespaces)
        }
        return "New Conversation"
    }

    static func prettyModel(_ id: String) -> String {
        var parts = id.replacingOccurrences(of: "claude-", with: "").split(separator: "-").map(String.init)
        if let last = parts.last, last.count == 8, Int(last) != nil { parts.removeLast() }
        guard let family = parts.first else { return id }
        let version = parts.dropFirst().filter { Int($0) != nil }.joined(separator: ".")
        let extra = parts.dropFirst().filter { Int($0) == nil }.joined(separator: " ")
        return [family.capitalized, version, extra].filter { !$0.isEmpty }.joined(separator: " ")
    }

    // MARK: What the user does

    /// Sends the composer's text and images.
    func submit() {
        let typed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty || !attachments.isEmpty || !quotes.isEmpty else { return }
        let text = QuoteFormat.prompt(quotes, typed: typed)
        let images = attachments
        draft = ""
        attachments = []
        quotes = []
        post(text, images: images)
    }

    /// Names the conversation, and its agent's session if it keeps names
    /// (Claude Code's /rename), now if it's idle, else as soon as it is.
    func rename(_ name: String) {
        title = name
        guard provider.capabilities.contains(.rename) else { return }
        pendingName = name
        sendPendingName()
    }

    internal func sendPendingName() {
        guard let name = pendingName, let session, isReady, phase == .idle, !turnRunning, requests.isEmpty else { return }
        pendingName = nil
        session.rename(name)
    }

    /// Puts the keyboard back in the message (after a comment).
    func focusComposer() { composerFocus += 1 }

    func post(_ text: String, images: [NSImage] = []) {
        suggestion = nil
        // The first prompt after a handoff carries the conversation before it.
        let sent = handoff?.prompt(text) ?? text
        handoff = nil
        let uuid = UUID().uuidString.lowercased()
        // Claude is busy: Claude Code queues it.
        let item = transcript.addPrompt(text, images: images, queuedAs: turnRunning ? uuid : nil)
        if !turnRunning { beginTurn(prompt: uuid) }
        turnRunning = true
        waitingPrompts.insert(uuid)
        phase = .working
        linkObserver?(.prompt(id: uuid, text: text, images: images.count, queued: item.queued))
        let encoded = images.compactMap(Self.png)
        if isReady {
            session?.send(text: sent, images: encoded, uuid: uuid)
        } else {
            pendingPrompts.append((sent, encoded, uuid, item))
            startIfNeeded()
        }
    }

    /// The suggestion into the empty composer, to edit or send.
    func acceptSuggestion() {
        guard let s = suggestion, draft.isEmpty else { return }
        draft = s
        suggestion = nil
    }

    internal func beginTurn(prompt: String?) {
        suggestion = nil
        interrupted = false
        turnStarted = Date()
        turnPrompt = prompt
        activity.reset()
    }

    /// Stops the turn, like Esc in the CLI.
    func interrupt() {
        guard phase == .working || !requests.isEmpty else { return }
        if withdrawUnsentPrompts() { return }
        interrupted = true
        requests.removeAll()
        guard let session, isReady else { return }
        let count = resultCount
        Task { try? await session.interrupt() }
        // If Claude Code never took the prompt up, no result is coming.
        if let prompt = turnPrompt, waitingPrompts.contains(prompt) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                guard let self, self.turnRunning, self.interrupted, self.resultCount == count,
                      self.waitingPrompts.contains(prompt) else { return }
                self.endTurn(at: Date(), duration: nil)
                self.append(.error, "Claude Code never picked up that message, so there was nothing to stop. Send it again.")
            }
        }
    }

    /// Stopped before the agent started: the prompts go back to the composer.
    private func withdrawUnsentPrompts() -> Bool {
        guard !pendingPrompts.isEmpty, !isReady else { return false }
        let withdrawn = pendingPrompts
        pendingPrompts = []
        for p in withdrawn {
            waitingPrompts.remove(p.uuid)
        }
        linkObserver?(.promptsWithdrawn(withdrawn.map(\.uuid)))
        items.removeAll { item in withdrawn.contains { $0.item === item } }
        draft = (withdrawn.map(\.item.text) + [draft]).filter { !$0.isEmpty }.joined(separator: "\n\n")
        attachments = withdrawn.flatMap(\.item.images) + attachments
        turnRunning = false
        turnPrompt = nil
        turnStarted = nil
        phase = launching ? .starting : .idle
        return true
    }

    func respond(to request: Request, _ decision: PermissionDecision) {
        requests.removeAll { $0.id == request.id }
        if case .deny(_, true) = decision { interrupted = true }
        if case .choice(let id) = decision,
           request.permission.choices.first(where: { $0.id == id })?.kind == .rejectAndStop { interrupted = true }
        session?.respond(to: request.permission, with: decision)
    }

    /// The model in use, as listed (the provider's default before one is known).
    var currentModel: AgentInfo.Model? {
        let id = model ?? pickedModel
        guard let id else { return models.first(where: \.isDefault) }
        return models.first { $0.value == id } ?? models.first { $0.resolved == id }
    }

    /// The effort in force: the chosen one, else what the agent reports,
    /// else the model's default.
    var effectiveEffort: String? { effort ?? agentEffort ?? currentModel?.defaultEffort }

    /// For the turns that follow. Never shows a level the agent didn't take:
    /// what it reports back wins, with a note when that differs.
    func setEffort(_ value: String?) {
        let previous = effort
        effort = value
        guard let session, isReady else { return }  // applied when it starts
        Task { [weak self] in
            do {
                let now = try await session.setEffort(value)
                self?.effortTook(value, now)
            } catch {
                guard let self else { return }
                self.effort = previous
                self.append(.error, "Couldn’t change the reasoning effort: \(error.localizedDescription)")
            }
        }
    }

    private func effortTook(_ asked: String?, _ now: String?) {
        if let now { agentEffort = now }
        // None chosen: what's in force is the model's default, kept so a
        // tab not started yet can tick it (Claude Code's model list doesn't
        // say). Not from a resumed ACP session, whose level may be a choice.
        if asked == nil, let now, let m = currentModel, m.defaultEffort == nil, m.efforts.contains(now),
           provider is ClaudeProvider || launch.resume == nil {
            let learned = ModelCatalog.learnDefaultEffort(now, for: m, provider: provider.id, in: models)
            if !learned.isEmpty { models = learned }
        }
        guard let asked, let now, now != asked else { return }
        effort = now
        append(.error, "\(provider.productName) didn’t take the “\(asked)” effort; it’s using “\(now)”.")
    }

    func setModel(_ value: String) {
        model = value
        pickedModel = value
        // Another model may not take the effort chosen for this one.
        if let e = effort, let m = currentModel, !m.efforts.isEmpty, !m.efforts.contains(e) { setEffort(nil) }
        guard let session, isReady else { return }  // applied when it starts
        Task { [weak self] in
            do { try await session.setModel(value) } catch { self?.append(.error, error.localizedDescription) }
        }
    }

    /// The mode chosen in this tab (not the agent's default): saved with the
    /// tab and put back when it's restored.
    internal(set) var chosenMode: String?

    func setPermissionMode(_ mode: String) {
        let previous = permissionMode
        let previousChoice = chosenMode
        permissionMode = mode
        chosenMode = mode
        guard let session, isReady else { pendingMode = mode; return }
        Task { [weak self] in
            do {
                let effective = try await session.setPermissionMode(mode)
                guard let self, self.permissionMode == mode, let effective, effective != mode else { return }
                self.noteModeChange(effective)
            } catch {
                // Refused: the menu shows the mode still in effect, and why.
                guard let self else { return }
                if self.permissionMode == mode {
                    self.permissionMode = previous
                    self.chosenMode = previousChoice
                }
                self.append(.error, error.localizedDescription)
            }
        }
    }

    internal func noteModeChange(_ mode: String) {
        permissionMode = mode
        noteOffered(mode)
    }

    /// Like Shift-Tab in the CLI.
    func cyclePermissionMode() {
        let modes = menuModes.filter(\.cycles).map(\.id)
        let i = modes.firstIndex(of: permissionMode) ?? -1
        setPermissionMode(modes[(i + 1) % modes.count])
    }

    /// Turns Remote Control on or off. Off with no agent running, turning it
    /// on starts the agent (a restored tab's starts on its first prompt).
    func setRemoteControl(_ enabled: Bool) {
        remoteControlChoice = enabled
        guard let session, isReady else {
            remoteControl = enabled ? .connecting : .off
            if enabled { startIfNeeded() }  // applied once it's ready (launch)
            return
        }
        applyRemoteControl(enabled, session: session)
    }

    private func applyRemoteControl(_ enabled: Bool, session: AgentSession) {
        let previous = remoteControl
        remoteControl = enabled ? .connecting : .off
        Task { [weak self] in
            do {
                let url = try await session.setRemoteControl(enabled, name: self?.title)
                // Only if it's still what's wanted (not switched back meanwhile).
                guard let self, self.session === session, self.remoteControlWanted == enabled else { return }
                self.remoteControl = enabled ? .on(url) : .off
            } catch {
                guard let self, self.session === session, self.remoteControlWanted == enabled else { return }
                let why = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                if enabled {
                    self.remoteControl = .failed(why)
                } else {
                    // Still on: say so, and why it couldn't be turned off.
                    self.remoteControl = previous
                    self.append(.error, "Couldn’t turn off Remote Control: \(why)")
                }
            }
        }
    }

    func stopTask(_ id: String) {
        guard let session else { return }
        Task { try? await session.stopTask(id) }
    }

    // MARK: The agent

    /// Starts the agent: a new conversation does at once, a restored one on its first prompt.
    func startIfNeeded() {
        guard session == nil, !launching else { return }
        launching = true
        stopping = false
        if phase == .idle { phase = .starting }
        Task { [weak self] in await self?.launch() }
    }

    private func launch() async {
        do {
            let session = try await makeSession(cwd, launch)
            session.onEvent = { [weak self] in self?.handle($0) }
            self.session = session
            let info = try await session.start()
            let known = ModelCatalog.remember(info.models, for: provider.id)
            if !known.isEmpty { models = known }
            commands = info.commands
            if let mode = info.permissionMode { noteModeChange(mode) }
            if let picked = pickedModel {
                try? await session.setModel(picked)
                model = picked
            }
            agentEffort = info.effort
            if provider.capabilities.contains(.effort) {
                // The chosen effort, or (none chosen) what's in effect, read
                // without holding up the start.
                let chosen = effort
                Task { [weak self] in
                    guard let now = try? await session.setEffort(chosen) else { return }
                    self?.effortTook(chosen, now)
                }
            }
            if let mode = pendingMode {
                pendingMode = nil
                if mode != permissionMode || info.permissionMode == nil {
                    // Never show a mode the agent isn't in: if it refuses,
                    // the menu keeps the real one and says why.
                    do {
                        let effective = try await session.setPermissionMode(mode)
                        noteModeChange(effective ?? mode)
                    } catch {
                        append(.error, "Couldn’t switch to \(self.mode(mode).name): \(error.localizedDescription)")
                    }
                }
            }
            launching = false
            remoteControlAvailable = info.remoteControlAvailable
            remoteControlAutoEnable = info.remoteControlAutoEnable
            if remoteControlAvailable, remoteControlWanted {
                applyRemoteControl(true, session: session)
            } else {
                remoteControl = .off
            }
            let waiting = pendingPrompts
            pendingPrompts = []
            for p in waiting { session.send(text: p.text, images: p.images, uuid: p.uuid) }
            if waiting.isEmpty, phase == .starting { phase = .idle }
            refreshContextUsage()
            sendPendingName()
        } catch {
            launching = false
            let hadPrompts = !pendingPrompts.isEmpty
            remoteControl = .off
            let stillRunning = session
            session = nil
            if let stillRunning { await stillRunning.stop() }
            for p in pendingPrompts { waitingPrompts.remove(p.uuid) }
            pendingPrompts = []
            turnRunning = false
            turnStarted = nil
            phase = .idle
            append(.error, (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            if hadPrompts { alerts.send(.error) }
        }
    }

    /// Ends the agent (the tab is closing).
    func stop() async {
        stopping = true
        let s = session
        session = nil
        await s?.stop()
    }

    /// For quitting: the running Claude Code sessions.
    var claudeCodeSession: ClaudeCodeSession? { session as? ClaudeCodeSession }

    func refreshContextUsage() {
        guard let session, isReady else { return }
        Task { [weak self] in
            guard let p = try? await session.contextPercent() else { return }
            self?.contextPercent = p
        }
    }

    /// Everything the agent reports.
    func handle(_ event: AgentEvent) {
        switch event {
        case .update(let u):
            linkObserver?(.update(u))
            apply(u, live: true)
        case .permissionRequest(let r):
            requests.append(Request(permission: r))
            alerts.send(.attention)
        case .permissionCancelled(let id):
            requests.removeAll { $0.id == id }
        case .exited(_, let error):
            agentExited(error: error)
        }
    }

    private func agentExited(error: String?) {
        session = nil
        launching = false
        // Its Remote Control session ended with it; the next start turns it
        // on again if it was on (remoteControlChoice).
        remoteControl = .off
        suggestion = nil
        requests.removeAll()
        backgroundTasks = []
        let wasWorking = phase == .working
        if turnRunning { endTurn(at: Date(), duration: nil) }
        waitingPrompts.removeAll()
        phase = .idle
        if stopping { return }
        if let error, forkSource != nil, error.contains("No message found") {
            append(.error, "Claude Code can’t fork from before the conversation was compacted. Fork from a later reply.")
        } else if let error {
            append(.error, error)
            // A turn that was running says so when it ends (endTurn).
            if !wasWorking { alerts.send(.error) }
        } else if wasWorking {
            append(.error, "Claude Code stopped.")
        }
    }

    // MARK: Helpers

    internal func append(_ kind: ConversationItem.Kind, _ text: String) {
        transcript.append(kind, text)
        linkObserver?(.line(kind, text))
    }

    /// A turn ended (its result, an interrupt nobody answered, an exit).
    internal func endTurn(at date: Date, duration: Int?) {
        let stoppedByUser = interrupted
        let turnStart = transcript.turnStart
        finishStreaming()
        markTurnEnd(at: date, duration: duration)
        turnRunning = false
        turnStarted = nil
        turnPrompt = nil
        interrupted = false
        requests.removeAll()
        phase = .idle
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.sendPendingName()
            // Next turn of the run loop: an exit's error is in the transcript by then.
            guard !stoppedByUser, !self.stopping, !self.turnRunning else { return }
            let failed = self.items.dropFirst(turnStart).contains { $0.kind == .error }
            self.alerts.send(failed ? .error : .done)
        }
    }

    internal func markTurnEnd(at date: Date?, duration: Int?) { transcript.markTurnEnd(at: date, duration: duration) }

    internal func finishStreaming() { transcript.finishStreaming() }

    private static func png(_ image: NSImage) -> AgentImage? {
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let data = rep.representation(using: .png, properties: [:]) else { return nil }
        return AgentImage(mediaType: "image/png", base64: data.base64EncodedString())
    }

}
